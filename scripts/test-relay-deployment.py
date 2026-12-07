#!/usr/bin/env python3
"""Exercise isolated Linux relay + TLS containers, never a public deployment."""
import argparse
import json
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--relay-image", help="isolated locally built candidate image; never updates a public server")
    args = parser.parse_args()
    project = "zvyaz-test-" + uuid.uuid4().hex[:12]
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        port = listener.getsockname()[1]
    env = dict(os.environ, ZVYAZ_DOMAIN="relay.invalid", ZVYAZ_BIND="127.0.0.1",
               ZVYAZ_HTTPS_PORT=str(port), ZVYAZ_TEST_COMPOSE_PROJECT=project)
    compose = ["docker", "compose", "-p", project, "-f", "deploy/compose.yaml",
               "-f", "deploy/compose.test.yaml"]

    def run(command, *, capture=False, timeout=180):
        result = subprocess.run(command, cwd=ROOT, env=env, check=True,
                                stdout=subprocess.PIPE if capture else None,
                                text=True, timeout=timeout)
        return result.stdout if capture else None

    def cp(*command, **kwargs):
        return run(compose + list(command), **kwargs)

    def extract(service, source, destination):
        fd = os.open(destination, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, "wb") as output:
            subprocess.run(compose + ["exec", "-T", service, "cat", source],
                           cwd=ROOT, env=env, check=True, stdout=output, timeout=15)

    build = ROOT / "build"
    build.mkdir(exist_ok=True)
    report_path = build / "relay-deployment-report.json"
    # Do not leave an old successful report after a new failed run.
    report_path.write_text(json.dumps({"status": "running", "project": project}) + "\n")
    with tempfile.TemporaryDirectory(prefix="relay-fixture-", dir=build) as temp:
        temp = Path(temp)
        try:
            if args.relay_image:
                import re
                if not re.fullmatch(r"[A-Za-z0-9._:/-]{1,200}", args.relay_image):
                    raise ValueError("invalid candidate image")
                override=temp / "candidate.yaml"
                override.write_text("services:\n  relay:\n    image: "+args.relay_image+"\n    platform: linux/amd64\n")
                compose.extend(["-f", str(override)])
            if not args.no_build:
                cp("build", timeout=1800)
            cp("up", "-d", "--wait", "--wait-timeout", "90")
            extract("tls", "/data/caddy/pki/authorities/local/root.crt", temp / "ca.pem")
            context = ssl.create_default_context(cafile=str(temp / "ca.pem"))
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                                 urllib.request.HTTPSHandler(context=context))
            health = f"https://127.0.0.1:{port}/healthz"

            def wait_healthy():
                deadline = time.monotonic() + 30
                while True:
                    try:
                        with opener.open(health, timeout=2) as response:
                            assert response.status == 200
                            return
                    except (OSError, urllib.error.URLError):
                        if time.monotonic() >= deadline:
                            raise
                        time.sleep(0.25)

            wait_healthy()
            try:
                opener.open(f"https://127.0.0.1:{port}/not-a-route", timeout=2)
                raise AssertionError("unexpected public route")
            except urllib.error.HTTPError as error:
                assert error.code == 404
            cp("exec", "-T", "tls", "caddy", "validate", "--config",
               "/etc/caddy/Caddyfile", "--adapter", "caddyfile")
            run(["docker", "run", "--rm", "--read-only", "--cap-drop=ALL",
                 "--security-opt=no-new-privileges:true", "--entrypoint", "caddy",
                 "-e", "ZVYAZ_DOMAIN=relay.invalid", "-v",
                 f"{ROOT / 'deploy/Caddyfile.container'}:/etc/caddy/Caddyfile:ro",
                 "zvyaz-caddy:2.11.9", "validate", "--config", "/etc/caddy/Caddyfile",
                 "--adapter", "caddyfile"])
            cp("exec", "-T", "relay", "/usr/local/bin/zvyaz-relay", "provision",
               "/var/lib/zvyaz/relay.sqlite", "/var/lib/zvyaz/fixture.secret.json")
            extract("relay", "/var/lib/zvyaz/fixture.secret.json", temp / "credentials.json")
            env.update(ZVYAZ_TEST_CA_FILE=str(temp / "ca.pem"),
                       ZVYAZ_TEST_CREDENTIALS=str(temp / "credentials.json"),
                       ZVYAZ_TEST_RELAY_URL=f"wss://127.0.0.1:{port}")
            test = ["cargo", "test", "-p", "zvyaz-relay", "--test", "deployed_relay", "--locked"]
            run(test + ["linux_tls_routing_and_live_revocation", "--", "--ignored"])
            cp("exec", "-T", "relay", "/usr/local/bin/zvyaz-relay", "provision",
               "/var/lib/zvyaz/relay.sqlite", "/var/lib/zvyaz/expiry.secret.json", "8")
            extract("relay", "/var/lib/zvyaz/expiry.secret.json", temp / "expiry.json")
            env["ZVYAZ_TEST_EXPIRING_CREDENTIALS"] = str(temp / "expiry.json")
            run(test + ["linux_tls_expiry_closes_live_connections", "--", "--ignored"])
            # Recreate the pair in dependency order: they share a network
            # namespace. Keep named volumes, including the revoked route.
            cp("down")
            cp("up", "-d", "--wait", "--wait-timeout", "90")
            wait_healthy()
            run(test + ["revoked_credentials_stay_revoked_after_restart", "--", "--ignored"])
            run(test + ["expired_credentials_stay_expired_after_restart", "--", "--ignored"])
            ids = cp("ps", "-q", capture=True).split()
            containers = json.loads(run(["docker", "inspect", *ids], capture=True))
            for container in containers:
                assert container["Config"]["User"] == "10001:10001"
                host = container["HostConfig"]
                assert host["ReadonlyRootfs"] and host["CapDrop"] == ["ALL"]
                assert "no-new-privileges:true" in host["SecurityOpt"]
                assert host["Memory"] <= 192 * 1024 * 1024 and host["Memory"] > 0
                assert host["NetworkMode"] != "host"
                for internal, bindings in (host["PortBindings"] or {}).items():
                    assert internal == "8443/tcp"
                    assert bindings == [{"HostIp": "127.0.0.1", "HostPort": str(port)}]
            permissions = cp("exec", "-T", "relay", "stat", "-c", "%a %u %g",
                             "/var/lib/zvyaz/relay.sqlite", "/var/lib/zvyaz/fixture.secret.json",
                             capture=True).splitlines()
            assert permissions == ["600 10001 10001"] * 2
            stats = run(["docker", "stats", "--no-stream", "--format", "{{json .}}", *ids], capture=True)
            image_info=json.loads(run(["docker","image","inspect",*[c["Image"] for c in containers]],capture=True))
            report = dict(status="passed", scope="local Linux containers; private fixture CA; no VPS/device test",
                          checked_at_utc=time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                          image_platforms=[i["Os"]+"/"+i["Architecture"] for i in image_info],
                          relay_candidate=args.relay_image,
                          docker_host_platform=run(["docker", "version", "--format", "{{.Server.Os}}/{{.Server.Arch}}"], capture=True).strip(),
                          checks=["TLS health + 404", "production Caddy config validates", "role separation",
                                  "1 MiB opaque WSS transfer + reverse direction", "live revocation",
                                  "revocation persists across restart", "live expiry and expiry persists across restart", "non-root/read-only/caps/loopback ports",
                                  "SQLite and bootstrap mode 0600"],
                          images=[c["Image"] for c in containers],
                          idle_snapshot=[json.loads(line) for line in stats.splitlines()])
            report_path.write_text(json.dumps(report, indent=2) + "\n")
            print(f"Deployment fixture passed. Report: {report_path}", flush=True)
        except BaseException:
            report_path.write_text(json.dumps({"status": "failed", "scope": "local deployment fixture"}) + "\n")
            raise
        finally:
            # Only this invocation's named project and its disposable volumes.
            cp("down", "--volumes", "--remove-orphans", timeout=60)


if __name__ == "__main__":
    main()
