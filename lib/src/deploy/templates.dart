/// Curated ARM64-verified self-hosted container templates.
///
/// Every template routes through the standard prebuilt-image pipeline
/// (`runtime: 'image'`), enforcing digest pinning, cgroup CPU/RAM caps,
/// and atomic health-checked promotion/rollback.
class Arm64Template {
  const Arm64Template({
    required this.id,
    required this.name,
    required this.tagline,
    required this.image,
    required this.port,
    required this.healthPath,
    required this.cpuCores,
    required this.memoryMib,
    required this.category,
  });

  final String id;
  final String name;
  final String tagline;
  final String image;
  final int port;
  final String healthPath;
  final double cpuCores;
  final int memoryMib;
  final String category;

  Map<String, String> toRunnerFields() => {
    'runtime': 'image',
    'image': image,
    'port': '$port',
    'health-path': healthPath,
    'cpu-cores': cpuCores == cpuCores.roundToDouble()
        ? '${cpuCores.toInt()}'
        : '$cpuCores',
    'memory-mib': '$memoryMib',
  };
}

const curatedArm64Templates = <Arm64Template>[
  Arm64Template(
    id: 'uptime-kuma',
    name: 'Uptime Kuma',
    tagline: 'Self-hosted status page & uptime monitor',
    image: 'louislam/uptime-kuma:1',
    port: 3001,
    healthPath: '/',
    cpuCores: 0.5,
    memoryMib: 256,
    category: 'Monitoring',
  ),
  Arm64Template(
    id: 'pocketbase',
    name: 'PocketBase',
    tagline: 'Realtime SQLite backend, auth & file storage',
    image: 'ghcr.io/muchobien/pocketbase:latest',
    port: 8090,
    healthPath: '/api/health',
    cpuCores: 0.5,
    memoryMib: 128,
    category: 'Backend',
  ),
  Arm64Template(
    id: 'n8n',
    name: 'n8n',
    tagline: 'Workflow automation & webhook orchestrator',
    image: 'docker.n8n.io/n8nio/n8n:latest',
    port: 5678,
    healthPath: '/healthz',
    cpuCores: 1.0,
    memoryMib: 512,
    category: 'Automation',
  ),
  Arm64Template(
    id: 'nginx-whoami',
    name: 'Nginx / Whoami',
    tagline: 'Lightweight unprivileged ARM64 web probe',
    image: 'nginxinc/nginx-unprivileged:alpine',
    port: 8080,
    healthPath: '/',
    cpuCores: 0.5,
    memoryMib: 96,
    category: 'Web',
  ),
];
