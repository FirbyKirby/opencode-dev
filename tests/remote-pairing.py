"""Opt-in public relay test; run only on an approved disposable host.

Do not print subprocess output, URLs, HTTP bodies, or exception strings: they may
contain the route or credentials. This script never mounts the checkout.
"""

import base64
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class TestFailure(Exception):
    """A deliberately redacted diagnostic suitable for CI logs."""


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


opener = build_opener(NoRedirect())


def docker(*args, what, timeout=30):
    try:
        process = subprocess.run(
            ["docker", *args], capture_output=True, text=True, timeout=timeout, check=False,
        )
    except subprocess.TimeoutExpired:
        raise TestFailure(f"{what} timed out") from None
    if process.returncode:
        raise TestFailure(f"{what} failed (exit {process.returncode})")
    return process.stdout.strip()


def request(url, *, credential=None, headers=None, method="GET", payload=None):
    request_headers = {"Accept": "application/json", **(headers or {})}
    if credential is not None:
        basic = base64.b64encode(f"opencode:{credential}".encode()).decode()
        request_headers["Authorization"] = f"Basic {basic}"
    data = None
    if payload is not None:
        data = json.dumps(payload).encode()
        request_headers["Content-Type"] = "application/json"
    try:
        with opener.open(Request(url, data=data, headers=request_headers, method=method), timeout=5) as reply:
            return reply.status, reply.read(1024 * 1024)
    except HTTPError as error:
        with error:
            return error.code, b""
    except (URLError, TimeoutError, OSError):
        return 0, b""


def json_request(url, *, what, **kwargs):
    status, body = request(url, **kwargs)
    if status != 200:
        raise TestFailure(f"{what} returned HTTP {status or 'unavailable'}")
    try:
        data = json.loads(body)
    except ValueError:
        raise TestFailure(f"{what} did not return JSON") from None
    if not isinstance(data, dict):
        raise TestFailure(f"{what} did not return a JSON object")
    return data


def find_relay(info):
    for url in info.get("urls", []):
        parsed = urlsplit(url)
        if (parsed.scheme == "https" and parsed.netloc == parsed.hostname
                and re.fullmatch(r"[a-z0-9-]+\.[a-z0-9-]+\.opentunnel\.xyz", parsed.netloc)
                and parsed.path in ("", "/") and not parsed.query and not parsed.fragment):
            return url.rstrip("/")
    return None


def wait_online(local, password, phase, *, expected_url=None):
    deadline = time.monotonic() + 160
    relay_seen = False
    while time.monotonic() < deadline:
        try:
            info = json_request(local + "/api/info", credential=password, what="Local server info")
            relay = find_relay(info)
            if relay:
                relay_seen = True
                if expected_url is not None and relay != expected_url:
                    raise TestFailure(f"{phase}: relay hostname changed")
                status, _ = request(relay + "/api/info", credential=password)
                if status == 200:
                    return relay
        except TestFailure as error:
            if relay_seen:
                raise error
        time.sleep(2)
    state = "reported but not reachable" if relay_seen else "not reported"
    raise TestFailure(f"{phase}: relay {state} before deadline")


def delete_relay(home, cli):
    identity = home / ".local/share/opentunnel/default"
    if not any((identity / name).is_file() for name in ("tunnel.json", "pending.json")):
        return
    result = subprocess.run(
        [cli, "delete", "--yes"], capture_output=True, timeout=40, check=False,
        env={**os.environ, "HOME": str(home),
             "XDG_DATA_HOME": str(home / ".local/share"),
             "XDG_CONFIG_HOME": str(home / ".config"),
             "XDG_STATE_HOME": str(home / ".local/state"),
             "OPENTUNNEL_API": "https://opentunnel.xyz"},
    )
    if result.returncode:
        raise TestFailure(f"Official OpenTunnel CLI could not delete the disposable relay (exit {result.returncode})")
    print("Disposable relay deleted using the official CLI.", flush=True)


def run(image, fixture, cli):
    home, projects = fixture / "home", fixture / "workspace"
    home.mkdir(mode=0o700)
    projects.mkdir(mode=0o700)
    flags = (
        "--env", f"PUID={os.getuid()}", "--env", f"PGID={os.getgid()}",
        "--mount", f"type=bind,src={home},dst=/home/opencode",
        "--mount", f"type=bind,src={projects},dst=/workspace",
    )
    password = secrets.token_urlsafe(32)
    server = None

    def start():
        nonlocal server
        # Set the handle before resolving the published port so cleanup runs if that fails.
        server = docker(
            "run", "-d", "--publish", "127.0.0.1::4096", *flags, image,
            "opencode", "serve", "--service", "--hostname", "0.0.0.0", "--port", "4096",
            what="Managed server start",
        )
        return local_url()

    def local_url():
        return "http://" + docker("port", server, "4096/tcp", what="Local port lookup")

    def assert_startup_logs(phase):
        logs = docker("logs", server, what=f"{phase}: container logs")
        for needle in ("mode=managed", "remote pairing: enabled"):
            if needle not in logs:
                raise TestFailure(f"{phase}: startup logs did not report {needle!r}")

    def assert_probe_reports_connected(phase):
        try:
            result = subprocess.run(
                ["docker", "exec", "--user", f"{os.getuid()}:{os.getgid()}",
                 server, "/usr/local/bin/opencode-remote-probe"],
                capture_output=True, text=True, timeout=200, check=False,
            )
        except subprocess.TimeoutExpired:
            raise TestFailure(f"{phase}: the remote availability probe did not finish") from None
        if "remote tunnel: connected" not in (result.stdout + result.stderr):
            raise TestFailure(f"{phase}: the remote availability probe did not report a connected tunnel")
        print(f"{phase}: startup logs and the remote availability probe report a connected tunnel.", flush=True)

    try:
        docker("run", "--rm", *flags, image, "opencode", "service", "set", "password", password,
               what="Persisting fixture password")
        docker("run", "--rm", *flags, image, "opencode", "service", "set", "remote", "true",
               what="Disposable relay provisioning", timeout=190)
        local = start()
        relay = wait_online(local, password, "Initial start")
        assert_startup_logs("Initial start")
        assert_probe_reports_connected("Initial start")
        status, _ = request(relay + "/api/info")
        if status not in (401, 403):
            raise TestFailure("The exposed fixture did not reject an unauthenticated request")

        code = json_request(relay + "/api/pair", credential=password, method="POST", what="Relay pairing")["code"]
        paired = json_request(relay + "/auth/connect/" + quote(code, safe=""), what="Pairing redemption")["token"]
        title = "Continuity fixture"
        session = json_request(
            relay + "/api/session", credential=paired, method="POST",
            payload={"title": title, "location": {"directory": "/workspace"}}, what="Creating fixture session",
        )["data"]
        session_id = session["id"]

        def verify(phase, local):
            wait_online(local, password, phase, expected_url=relay)
            assert_startup_logs(phase)
            assert_probe_reports_connected(phase)
            restored = json_request(
                relay + "/api/session/" + quote(session_id, safe=""), credential=paired,
                what=f"{phase}: session fetch with original paired credential",
            )["data"]
            if restored.get("id") != session_id or restored.get("title") != title:
                raise TestFailure(f"{phase}: the original session was not restored")
            print(f"{phase}: same relay hostname, original paired credential, original session.", flush=True)

        docker("restart", server, what="Managed server restart")
        verify("Restart", local_url())
        previous = server
        docker("rm", "-f", server, what="Removing first fixture")
        server = None
        local = start()
        if server == previous:
            raise TestFailure("Recreation did not produce a new container")
        verify("Recreation", local)
    finally:
        try:
            if server:
                docker("rm", "-f", server, what="Removing fixture container")
        finally:
            delete_relay(home, cli)


def main():
    if len(sys.argv) != 3 or os.environ.get("GITHUB_ACTIONS") != "true":
        raise TestFailure("Use the explicitly approved hosted verification workflow")
    with tempfile.TemporaryDirectory(prefix="opencode-relay-") as temp:
        run(sys.argv[1], Path(temp), sys.argv[2])


if __name__ == "__main__":
    try:
        main()
    except TestFailure as error:
        sys.exit(str(error))
    except Exception as error:
        sys.exit(f"Remote pairing fixture failed ({type(error).__name__}); sensitive details omitted.")
