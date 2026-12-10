"""Boot an exported ARM64 guest and exercise a real Docker rollout inside it."""

from collections import deque
from pathlib import Path
from queue import Empty, Queue
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Lock, Thread
from time import monotonic


GUEST_TEST = r"""cd /opt/deployee; sh <<'DEPLOYEE_SMOKE'
set -eu
test "$(uname -m)" = aarch64
timeout 75 sh -c 'until docker info >/dev/null 2>&1; do sleep 2; done'
mkdir /tmp/fixture
git -C /tmp/fixture init -q
cat > /tmp/fixture/Dockerfile <<'DOCKERFILE'
FROM busybox:1.37-musl
RUN mkdir /site && echo deployee-arm64 > /site/index.html
CMD ["busybox", "httpd", "-f", "-p", "8080", "-h", "/site"]
DOCKERFILE
git -C /tmp/fixture add .
git -C /tmp/fixture -c user.name=Test -c user.email=test@example.test commit -qm fixture
export BUILDKIT_PROGRESS=plain
python3 -m runner.deployee_runner --state /tmp/releases deploy /tmp/fixture \
    --cpu-cores 0.5 --memory-mib 96
python3 - <<'PY'
import subprocess
from pathlib import Path
from urllib.request import urlopen

from runner.legacy_python.deployee_runner import read_state

release = read_state(Path('/tmp/releases/releases.json'))['active']
with urlopen(f"http://127.0.0.1:{release['host_port']}/", timeout=3) as response:
    assert response.read().strip() == b'deployee-arm64'
cpu, period, memory = map(int, subprocess.check_output([
    'docker', 'exec', release['container'], 'cat',
    '/sys/fs/cgroup/cpu.max', '/sys/fs/cgroup/memory.max',
]).split())
assert cpu * 2 == period and memory == 96 * 1024**2
PY
printf '\nDEPLOYEE_GUEST_DEPLOYED\n'
DEPLOYEE_SMOKE
if [ "$?" -ne 0 ]; then printf '\nDEPLOYEE_GUEST_FAILED\n'; fi"""


def smoke(image):
    boot = Path(__file__).resolve().parents[1] / 'phone/headless/boot.sh'
    with TemporaryDirectory(prefix='deployee-guest-') as directory:
        for name in ('kernel', 'initramfs', 'root.qcow2'):
            shutil.copyfile(image / name, Path(directory) / name)
        with subprocess.Popen(
            ['sh', str(boot), directory], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            bufsize=0,
        ) as vm:
            lines = Queue()
            recent = deque(maxlen=35)
            console_input = Lock()

            def write(value):
                with console_input:
                    vm.stdin.write(value.encode('utf-8'))
                    vm.stdin.flush()

            def read_console():
                line = ''
                for raw in iter(lambda: vm.stdout.read(1), b''):
                    character = raw.decode('utf-8', errors='replace')
                    if character == '\n':
                        recent.append(line.rstrip())
                        lines.put(line.strip())
                        line = ''
                    else:
                        line += character
                        if line.endswith('\x1b[6n'):
                            # BusyBox's line editor asks the terminal for the cursor position.
                            write('\x1b[1;1R')
                            line = line[:-4]

            def send(command):
                write(command + '\n')

            def wait_for(marker, seconds):
                deadline = monotonic() + seconds
                while monotonic() < deadline:
                    try:
                        line = lines.get(timeout=1)
                        if line == marker:
                            return
                        if line == 'DEPLOYEE_GUEST_FAILED':
                            break
                    except Empty:
                        if vm.poll() is not None:
                            break
                raise RuntimeError(f'Guest did not report {marker}.\n' + '\n'.join(recent))

            reader = Thread(target=read_console, daemon=True)
            reader.start()
            try:
                # The console shell is started by init after OpenRC finishes starting Docker.
                # Send a proof command until the console is active or the guest has failed.
                deadline = monotonic() + 240
                while monotonic() < deadline and vm.poll() is None:
                    send("printf '\\nDEPLOYEE_GUEST_READY\\n'")
                    try:
                        wait_for('DEPLOYEE_GUEST_READY', 5)
                        break
                    except RuntimeError:
                        pass
                else:
                    raise RuntimeError('Guest did not start.\n' + '\n'.join(recent))

                print('ARM64 guest booted. Deploying the Dockerfile fixture.', flush=True)
                send(GUEST_TEST)
                wait_for('DEPLOYEE_GUEST_DEPLOYED', 300)
                send('poweroff')
                vm.wait(timeout=45)
            finally:
                if vm.poll() is None:
                    vm.kill()
                    vm.wait()
                reader.join()
    print('ARM64 guest booted, served HTTP, and enforced 0.5 CPU and 96 MiB RAM.')


if __name__ == '__main__':
    smoke(Path(sys.argv[1]).resolve())
