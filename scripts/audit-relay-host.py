#!/usr/bin/env python3
"""Read-only Linux inventory. Run on the server or through SSH stdin.

No environment variables, container commands, logs, private keys or full proxy
configs are emitted. Detailed proxy/TLS inspection follows this inventory.
"""
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess


def command(args, timeout=12):
    try:
        result = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True,
                                text=True, timeout=timeout, errors="replace")
        # Do not echo stderr: tools can include secret config values in errors.
        return result.returncode, result.stdout[:512 * 1024]
    except (OSError, subprocess.TimeoutExpired):
        return -1, ""


def report():
    if platform.system() != "Linux":
        return {"error": "Linux only; no server checks performed"}
    result = {"scope": "read-only inventory; no configuration changes"}
    os_release = {}
    for line in Path("/etc/os-release").read_text().splitlines():
        key, _, value = line.partition("=")
        if key in {"NAME", "VERSION", "VERSION_ID", "PRETTY_NAME", "ID"}:
            os_release[key] = value.strip('"')
    memory = {}
    for line in Path("/proc/meminfo").read_text().splitlines():
        key, _, value = line.partition(":")
        if key in {"MemTotal", "MemAvailable", "SwapTotal", "SwapFree"}:
            memory[key] = value.strip()
    disk = shutil.disk_usage("/")
    result["host"] = dict(os=os_release, architecture=platform.machine(), kernel=platform.release(),
                          cpus=os.cpu_count(), memory=memory,
                          root_disk_bytes=dict(total=disk.total, free=disk.free, used=disk.used))
    code, version = command(["docker", "version", "--format", "{{json .Server}}"])
    result["docker_available"] = code == 0
    if code == 0:
        data = json.loads(version)
        result["docker"] = {key: data.get(key) for key in ["Version", "ApiVersion", "Os", "Arch"]}
        _, info = command(["docker", "info", "--format", "{{json .}}"])
        if info:
            data = json.loads(info)
            result["docker_info"] = {key: data.get(key) for key in ["DockerRootDir", "LoggingDriver", "CgroupVersion", "SecurityOptions", "Driver"]}
        _, rows = command(["docker", "ps", "-a", "--no-trunc", "--format", "{{json .}}"])
        containers = []
        for line in rows.splitlines():
            data = json.loads(line)
            item = {key: data.get(key) for key in ["ID", "Names", "Image", "State", "Status", "Ports"]}
            # Inspect only narrowly selected fields; never Config.Env/Cmd.
            template = '{"mounts":{{json .Mounts}},"network_mode":{{json .HostConfig.NetworkMode}},"networks":{{json .NetworkSettings.Networks}},"labels":{{json .Config.Labels}}}'
            rc, raw = command(["docker", "inspect", "--format", template, data["ID"]])
            if rc == 0:
                details = json.loads(raw)
                labels = details.get("labels") or {}
                selected = {}
                for key, value in labels.items():
                    if key in {"com.docker.compose.project", "com.docker.compose.service", "com.docker.compose.project.working_dir", "com.docker.compose.project.config_files"}:
                        selected[key] = value
                    elif key.startswith("traefik.http.routers.") and key.endswith(".rule"):
                        # A full rule may match Authorization headers. Emit
                        # public hostnames only, never arbitrary match values.
                        hosts = []
                        for match in re.finditer(r"\bHost(?:SNI)?\(([^)]*)\)", value):
                            hosts.extend(re.findall(r"[`\"]([A-Za-z0-9.*-]+)[`\"]", match.group(1)))
                        selected[key + ".hosts_only"] = hosts
                    elif key.startswith("traefik.http.routers.") and key.endswith((".entrypoints", ".tls.certresolver", ".service")):
                        selected[key] = value[:256]
                item["routing_labels"] = selected
                item["network_mode"] = details.get("network_mode")
                item["networks"] = list((details.get("networks") or {}).keys())
                if any(name in str(item.get("Image", "")).lower() for name in ["nginx", "caddy", "traefik", "haproxy", "httpd"]):
                    item["proxy_mounts"] = [{key: mount.get(key) for key in ["Type", "Source", "Destination", "RW"]} for mount in details.get("mounts", [])]
            containers.append(item)
        result["containers"] = containers
    code, compose = command(["docker", "compose", "version", "--short"])
    result["compose"] = compose.strip() if code == 0 else "unavailable"
    sudo = os.geteuid() == 0 or command(["sudo", "-n", "true"])[0] == 0
    result["noninteractive_root_read_access"] = sudo
    prefix = [] if os.geteuid() == 0 or not sudo else ["sudo", "-n"]
    code, listeners = command(prefix + ["ss", "-H", "-lntup"])
    result["listeners"] = listeners.splitlines() if code == 0 else "unavailable"
    services = {}
    for name in ["nginx", "caddy", "traefik", "apache2", "haproxy", "docker"]:
        _, state = command(["systemctl", "is-active", name])
        services[name] = state.strip() or "unavailable"
    result["services"] = services
    firewall = {}
    for name, args in [("ufw", ["ufw", "status", "verbose"]),
                       ("nft", ["nft", "list", "ruleset"]),
                       ("iptables", ["iptables-save"]), ("ip6tables", ["ip6tables-save"])]:
        code, output = command(prefix + args)
        if code == 0:
            # Free-form rule comments/log prefixes can contain sensitive text.
            output = re.sub(r'(?:comment|prefix)\s+"(?:[^"\\]|\\.)*"', '[text omitted]', output)
            output = re.sub(r'--(?:comment|log-prefix)\s+(?:"(?:[^"\\]|\\.)*"|\S+)', '[text omitted]', output)
            firewall[name] = [line.split("#", 1)[0].rstrip() for line in output.splitlines() if not line.lstrip().startswith("#")]
        else:
            firewall[name] = "unavailable/permission denied"
    result["firewall"] = firewall
    files = []
    for name in ["/etc/nginx/nginx.conf", "/etc/caddy/Caddyfile", "/etc/traefik/traefik.yml", "/etc/traefik/traefik.yaml"]:
        path = Path(name)
        try:
            stat = path.stat()
            files.append(dict(path=name, mode=oct(stat.st_mode & 0o777), owner=stat.st_uid, size=stat.st_size))
        except OSError:
            pass
    result["proxy_config_inventory"] = files
    result["not_yet_verified"] = ["active proxy config and includes", "public TLS certificate and renewal",
                                  "provider firewall/NAT", "resource budget under load", "SSH E2E on physical iPhone"]
    return result


if __name__ == "__main__":
    print(json.dumps(report(), indent=2, ensure_ascii=False))
