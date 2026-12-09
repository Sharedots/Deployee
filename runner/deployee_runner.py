"""Build and promote trusted repository revisions on a local Docker host."""

import argparse
from contextlib import contextmanager
import http.client
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import tomllib
import uuid


class RunnerError(Exception):
    pass


def command(*args, capture=False, cwd=None, timeout=60, input_text=None):
    try:
        return subprocess.run(
            args, check=True, text=True, stdout=subprocess.PIPE if capture else None,
            cwd=cwd, timeout=timeout, input=input_text,
        ).stdout
    except (OSError, subprocess.SubprocessError) as error:
        raise RunnerError(f"{args[0]} {args[1]} failed: {error.__class__.__name__}") from error


@contextmanager
def snapshot(repo, revision, directory):
    path = PurePosixPath(directory)
    if path.is_absolute() or '..' in path.parts or '\\' in directory or ':' in directory:
        raise RunnerError('Project directory must be relative to the repository.')
    revision = command(
        'git', 'rev-parse', '--verify', '--end-of-options', revision + '^{commit}',
        capture=True, cwd=repo,
    ).strip()
    tree = revision if path == PurePosixPath('.') else f'{revision}:{path.as_posix()}'
    if command('git', 'cat-file', '-t', tree, capture=True, cwd=repo).strip() not in (
        'tree', 'commit',
    ):
        raise RunnerError('Project directory must select a committed tree.')
    with tempfile.TemporaryDirectory(prefix='deployee-') as temporary:
        archive = Path(temporary, 'source.tar')
        source = Path(temporary, 'source')
        source.mkdir()
        command('git', 'archive', '--format=tar', '-o', str(archive), tree, cwd=repo)
        with tarfile.open(archive) as entries:
            for entry in entries:
                name = PurePosixPath(entry.name)
                if (name.is_absolute() or '..' in name.parts or '\\' in entry.name
                        or ':' in entry.name or not (entry.isdir() or entry.isfile())):
                    raise RunnerError(f'Unsupported archive entry: {entry.name}')
                target = source.joinpath(*name.parts)
                if entry.isdir():
                    target.mkdir(parents=True, exist_ok=True)
                else:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with entries.extractfile(entry) as content, target.open('xb') as output:
                        shutil.copyfileobj(content, output)
                    if entry.mode & 0o111:
                        target.chmod(0o755)
        yield revision, source


IMAGES = {
    'node': {'24': 'node:24-bookworm-slim', '22': 'node:22-bookworm-slim'},
    'python': {'3.13': 'python:3.13-slim-bookworm', '3.12': 'python:3.12-slim-bookworm'},
}

DEFAULT_CPU_CORES = 1.0
DEFAULT_MEMORY_MIB = 512
MIB = 1024 ** 2


def host_resources():
    try:
        values = command(
            'docker', 'info', '--format',
            '{{.NCPU}} {{.MemTotal}} {{.MemoryLimit}} {{.CPUCfsQuota}} {{.SwapLimit}}',
            capture=True, timeout=16,
        ).split()
        cores, memory = map(int, values[:2])
    except (ValueError, RunnerError) as error:
        raise RunnerError('Could not read the Docker host CPU and memory limits.') from error
    if cores < 1 or memory < 16 * MIB or len(values) != 5:
        raise RunnerError('Docker reported invalid host capacity.')
    if values[2:4] != ['true', 'true']:
        raise RunnerError('This Docker host must support CPU quotas and memory limits.')
    return dict(cpu_cores=cores, memory_mib=memory // MIB, swap_limit=values[4] == 'true')


def check_host_limits(settings, capacity):
    if settings['cpu_cores'] > capacity['cpu_cores']:
        raise RunnerError(f"The Docker host has {capacity['cpu_cores']} CPU cores available.")
    if settings['memory_mib'] > capacity['memory_mib']:
        raise RunnerError(f"The Docker host has {capacity['memory_mib']} MiB of RAM available.")


def container_recipe(source):
    return next((name for name in ('Dockerfile', 'Containerfile') if (source / name).is_file()), None)


def plan(source, options):
    config_file = source / 'deployee.toml'
    settings = tomllib.loads(config_file.read_text(encoding='utf-8')) if config_file.is_file() else {}
    overrides = {
        'runtime', 'version', 'install', 'build', 'start', 'health_path', 'port',
        'cpu_cores', 'memory_mib', 'image',
    }
    unknown = settings.keys() - overrides
    if unknown:
        raise RunnerError(f'Unknown configuration keys: {", ".join(sorted(unknown))}')
    for key, value in vars(options).items():
        if key in overrides and value is not None:
            settings[key] = value
    recipe = container_recipe(source)
    evidence = {
        'node': 'package.json',
        'python': 'requirements.txt' if (source / 'requirements.txt').is_file() else 'pyproject.toml',
    }
    runtime = settings.get('runtime')
    if runtime is None and recipe:
        runtime, reason = 'docker', recipe
    elif runtime is None:
        matches = [key for key, file in evidence.items() if (source / file).is_file()]
        if len(matches) != 1:
            matches_text = ', '.join(matches) or 'none'
            raise RunnerError(f'Choose a runtime or project directory. Matches: {matches_text}')
        runtime = matches[0]
        reason = evidence[runtime]
    else:
        reason = 'explicit runtime'
    if runtime not in ('docker', 'node', 'python', 'image'):
        raise RunnerError('Runtime must be docker, node, python, or image.')
    install = settings.get('install')
    build = settings.get('build')
    start = settings.get('start')
    version = settings.get('version')
    image = settings.get('image')
    if runtime == 'image':
        if not isinstance(image, str) or not re.fullmatch(
            r'[a-zA-Z0-9][a-zA-Z0-9._/-]{0,200}(:[a-zA-Z0-9._-]{1,128})?(@sha256:[a-f0-9]{64})?',
            image,
        ):
            raise RunnerError('Provide a valid container image reference.')
        if install is not None or build is not None:
            raise RunnerError('Prebuilt images cannot define install or build steps.')
        reason = 'prebuilt image'
    elif runtime == 'docker':
        if recipe is None:
            raise RunnerError('Docker runtime requires a Dockerfile or Containerfile.')
        if install is not None or build is not None:
            raise RunnerError('Put Docker install and build steps in the Dockerfile.')
        if start is not None:
            raise RunnerError('Set Docker startup in the Dockerfile.')
        if version is not None:
            raise RunnerError('Set the runtime version in the Dockerfile.')
    elif runtime == 'node':
        package_file = source / 'package.json'
        if not package_file.is_file():
            raise RunnerError('Node runtime requires package.json.')
        package = json.loads(package_file.read_text(encoding='utf-8'))
        if not isinstance(package, dict) or not isinstance(package.get('scripts', {}), dict):
            raise RunnerError('package.json must contain an object with an optional scripts object.')
        scripts = package.get('scripts', {})
        if install is None:
            if not any((source / file).is_file() for file in ('package-lock.json', 'npm-shrinkwrap.json')):
                raise RunnerError('Provide an npm lockfile or an explicit install command.')
            install = 'npm ci'
        if build is None and scripts.get('build'):
            build = 'npm run build'
        if start is None and scripts.get('start'):
            start = 'npm start'
    else:
        if not any((source / name).is_file() for name in ('requirements.txt', 'pyproject.toml')):
            raise RunnerError('Python runtime requires requirements.txt or pyproject.toml.')
        if install is None:
            install = ('pip install -r requirements.txt' if (source / 'requirements.txt').is_file()
                       else 'pip install .')
    if runtime not in ('docker', 'image') and not start:
        raise RunnerError('Set a start command in deployee.toml or pass --start.')
    if runtime in IMAGES:
        versions = IMAGES[runtime]
        if version is None:
            version = next(iter(versions))
        if not isinstance(version, str) or version not in versions:
            raise RunnerError(f'Choose a supported {runtime} version: {", ".join(versions)}.')
    for step in (install, build, start):
        if step is not None and (not isinstance(step, str) or not step.strip() or '\0' in step):
            raise RunnerError('Install, build and start commands must be nonempty strings.')
    health_path = settings.get('health_path', '/')
    if (not isinstance(health_path, str) or not health_path.startswith('/')
            or any(not 33 <= ord(character) <= 126 for character in health_path)):
        raise RunnerError('Health path must be an ASCII HTTP path beginning with /.')
    port = settings.get('port', 8080)
    if type(port) is not int or not 1024 <= port <= 65535:
        raise RunnerError('Container port must be between 1024 and 65535.')
    cpu_cores = settings.get('cpu_cores', DEFAULT_CPU_CORES)
    if type(cpu_cores) not in (float, int) or not 0.1 <= cpu_cores < float('inf'):
        raise RunnerError('CPU limit must be at least 0.1 cores.')
    memory_mib = settings.get('memory_mib', DEFAULT_MEMORY_MIB)
    if type(memory_mib) is not int or memory_mib < 16:
        raise RunnerError('Memory limit must be at least 16 MiB.')
    return dict(runtime=runtime, version=version, reason=reason, install=install, build=build, start=start,
                port=port, health_path=health_path, cpu_cores=cpu_cores, memory_mib=memory_mib, image=image)


def dockerfile(settings):
    image = IMAGES[settings['runtime']][settings['version']]
    steps = [f'FROM {image}', 'WORKDIR /app', 'COPY . .']
    if settings['runtime'] == 'node':
        steps.append('RUN chown -R 1000:1000 /app')
        steps.append('USER 1000:1000')
        steps.append('ENV HOME=/home/node')
    for name in ('install', 'build'):
        if settings[name]:
            steps.append('RUN ' + json.dumps(['/bin/sh', '-c', settings[name]]))
    steps.extend(['USER 1000:1000', 'CMD ' + json.dumps(['/bin/sh', '-c', settings['start']])])
    return '\n'.join(steps) + '\n'


def healthy(release, seconds):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        connection = http.client.HTTPConnection('127.0.0.1', release['host_port'], timeout=1)
        try:
            connection.request('GET', release['health_path'])
            if 200 <= connection.getresponse().status < 300:
                return
        except (OSError, http.client.HTTPException):
            pass
        finally:
            connection.close()
        time.sleep(0.2)
    raise RunnerError(f"Health check failed for {release['container']} at {release['health_path']}.")


@contextmanager
def locked_state(directory):
    directory.mkdir(parents=True, exist_ok=True)
    lock = directory / 'deploy.lock'
    try:
        lock.mkdir()
    except FileExistsError as error:
        raise RunnerError(f'Another operation holds {lock}.') from error
    try:
        yield directory / 'releases.json'
    finally:
        lock.rmdir()


def read_state(file):
    return json.loads(file.read_text(encoding='utf-8')) if file.exists() else {}


def promote(file, active, previous):
    with tempfile.NamedTemporaryFile(
        mode='w', encoding='utf-8', dir=file.parent, delete=False,
    ) as output:
        temporary = Path(output.name)
        try:
            json.dump(dict(active=active, previous=previous), output, indent=2)
            output.flush()
        except BaseException:
            output.close()
            temporary.unlink(missing_ok=True)
            raise
    try:
        temporary.replace(file)
    finally:
        temporary.unlink(missing_ok=True)


def startup_error(name, error):
    try:
        state = json.loads(command(
            'docker', 'inspect', '--format', '{{json .State}}', name, capture=True,
        ))
    except (RunnerError, ValueError):
        return error
    if state.get('OOMKilled'):
        return RunnerError(f'Container {name} exceeded its memory limit during startup.')
    if state.get('Status') in ('exited', 'dead'):
        return RunnerError(f"Container {name} exited during startup with code {state['ExitCode']}.")
    return error


def deploy(file, source, revision, settings, options):
    capacity = host_resources()
    check_host_limits(settings, capacity)
    old = read_state(file).get('active')
    name = f"deployee-{revision[:10]}-{uuid.uuid4().hex[:12]}"
    port = str(settings['port'])
    image_digest = None
    if settings['runtime'] == 'image':
        image_ref = settings['image']
        command('docker', 'pull', '--platform', 'linux/arm64', image_ref, timeout=600)
        inspect_out = command(
            'docker', 'image', 'inspect', '--format', '{{json .RepoDigests}} {{.Id}}',
            image_ref, capture=True,
        ).strip()
        digests_json, image_id = inspect_out.rsplit(' ', 1)
        repo_digests = json.loads(digests_json) or []
        pinned_ref = repo_digests[0] if repo_digests else image_id
        image_digest = pinned_ref.split('@', 1)[1] if '@' in pinned_ref else image_id
        run_image = pinned_ref
    else:
        if settings['runtime'] == 'docker':
            recipe_name = container_recipe(source)
            if recipe_name is None:
                raise RunnerError('Docker runtime requires a Dockerfile or Containerfile.')
            definition, recipe = str(source / recipe_name), None
        else:
            definition, recipe = '-', dockerfile(settings)
        command(
            'docker', 'build', '--label', 'io.deployee.managed=true',
            '--label', f'org.opencontainers.image.revision={revision}',
            '-t', name, '-f', definition, str(source), timeout=900, input_text=recipe,
        )
        run_image = name
    flags = ['--env-file', str(options.env_file)] if options.env_file else []
    memory = f"{settings['memory_mib']}m"
    swap = ['--memory-swap', memory] if capacity['swap_limit'] else []
    run_cmd = [
        'docker', 'run', '-d', '--name', name,
        '--label', 'io.deployee.managed=true',
        '--cap-drop', 'ALL', '--security-opt', 'no-new-privileges',
        '--memory', memory, *swap,
        '--cpus', str(settings['cpu_cores']), '--pids-limit', '128',
        '--log-opt', 'max-size=10m', '--log-opt', 'max-file=3',
        '-p', f'127.0.0.1::{port}', *flags, '-e', f'PORT={port}',
    ]
    if settings['runtime'] != 'image':
        run_cmd.extend(['--user', '1000:1000'])
    run_cmd.append(run_image)
    if settings['runtime'] == 'image' and settings.get('start'):
        run_cmd.extend(['/bin/sh', '-c', settings['start']])
    try:
        command(*run_cmd, capture=True, timeout=180)
        try:
            address = command('docker', 'port', name, f'{port}/tcp', capture=True).strip()
            match = re.fullmatch(r'127\.0\.0\.1:([0-9]+)', address)
            if match is None:
                raise RunnerError('Docker did not report an IPv4 loopback endpoint.')
            release = dict(revision=revision, container=name, host_port=int(match[1]),
                           health_path=settings['health_path'], cpu_cores=settings['cpu_cores'],
                           memory_mib=settings['memory_mib'])
            if image_digest is not None:
                release['image'] = settings['image']
                release['image_digest'] = image_digest
            healthy(release, options.health_timeout)
        except RunnerError as error:
            failure = startup_error(name, error)
            if failure is error:
                raise
            raise failure from error
        command('docker', 'update', '--restart', 'unless-stopped', name, capture=True)
        promote(file, release, old)
    except (RunnerError, OSError):
        try:
            command('docker', 'rm', '-f', name, capture=True)
        except RunnerError as error:
            print(f'Cleanup of {name} failed: {error}', file=sys.stderr)
        else:
            try:
                if settings['runtime'] != 'image':
                    command('docker', 'image', 'rm', name, capture=True)
            except RunnerError as error:
                print(f'Cleanup of image {name} failed: {error}', file=sys.stderr)
        raise
    return release


def rollback(file, seconds):
    releases = read_state(file)
    previous = releases.get('previous')
    if previous is None:
        raise RunnerError('There is no previous release.')
    healthy(previous, seconds)
    promote(file, previous, releases['active'])
    return previous


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--state', type=Path, default=Path('.deployee-runner'))
    actions = parser.add_subparsers(dest='action', required=True)
    for name in ('plan', 'deploy'):
        action = actions.add_parser(name)
        action.add_argument('repo', type=Path, nargs='?')
        action.add_argument('--revision', default='HEAD')
        action.add_argument('--directory', default='.')
        action.add_argument('--runtime', choices=('node', 'python', 'docker', 'image'))
        action.add_argument('--image')
        action.add_argument('--version')
        action.add_argument('--install')
        action.add_argument('--build')
        action.add_argument('--start')
        action.add_argument('--port', type=int)
        action.add_argument('--health-path')
        action.add_argument('--cpu-cores', type=float)
        action.add_argument('--memory-mib', type=int)
    actions.choices['deploy'].add_argument('--env-file', type=Path)
    for action in (actions.choices['deploy'], actions.add_parser('rollback')):
        action.add_argument('--health-timeout', type=int, default=30, choices=range(1, 301),
                            metavar='SECONDS')
    actions.add_parser('status')
    options = parser.parse_args(argv)
    try:
        if options.action == 'status':
            result = read_state(options.state / 'releases.json')
        elif options.action == 'rollback':
            with locked_state(options.state) as file:
                result = rollback(file, options.health_timeout)
        else:
            if options.runtime == 'image' and options.repo is None:
                with tempfile.TemporaryDirectory(prefix='deployee-img-') as empty_dir:
                    settings = plan(Path(empty_dir), options)
                    revision = '0' * 40
                    if options.action == 'plan':
                        result = dict(revision=revision, **settings)
                    else:
                        with locked_state(options.state) as file:
                            result = deploy(file, Path(empty_dir), revision, settings, options)
            else:
                if options.repo is None:
                    raise RunnerError('Select a repository directory.')
                with snapshot(options.repo, options.revision, options.directory) as (revision, source):
                    settings = plan(source, options)
                    if options.action == 'plan':
                        result = dict(revision=revision, **settings)
                    else:
                        with locked_state(options.state) as file:
                            result = deploy(file, source, revision, settings, options)
        print(json.dumps(result, indent=2))
    except (RunnerError, OSError, ValueError, tarfile.TarError) as error:
        print(f'DePloyee: {error}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
