#!/usr/bin/env python3
"""Run Ansible with Phase-injected SSH credentials in temporary files."""
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


def run(command):
    if not command or command[0] not in ("ansible", "ansible-playbook"):
        raise ValueError("Usage: python3 scripts/ansible.py ansible[-playbook] ARGS...")
    required = ("INFRA_SSH_HOST", "INFRA_SSH_KEY", "INFRA_SSH_KNOWN_HOSTS")
    missing = [name for name in required if not os.environ.get(name, "").strip()]
    if missing:
        raise ValueError("Missing Phase secrets: " + ", ".join(missing))

    # Phase-fetched secrets are not automatically masked by GitHub Actions.
    if os.environ.get("GITHUB_ACTIONS") == "true":
        for name in required:
            for line in os.environ.get(name, "").splitlines():
                if line:
                    escaped = line.replace("%", "%25").replace("\r", "%0D")
                    print("::add-mask::" + escaped, flush=True)

    with tempfile.TemporaryDirectory(prefix="codictive-ssh-") as directory:
        key = Path(directory) / "key"
        known_hosts = Path(directory) / "known_hosts"
        for path, value in ((key, os.environ["INFRA_SSH_KEY"]),
                            (known_hosts, os.environ["INFRA_SSH_KNOWN_HOSTS"])):
            path.write_text(value.rstrip("\n") + "\n")
            path.chmod(0o600)
        public_key = subprocess.run(
            ["ssh-keygen", "-y", "-P", "", "-f", str(key)],
            capture_output=True, text=True, check=False,
        )
        if public_key.returncode:
            raise ValueError("INFRA_SSH_KEY must be a valid, unencrypted private SSH key")
        overrides = {
            "infra_controller_ssh_public_key": " ".join(public_key.stdout.split()[:2]),
            "ansible_host": os.environ["INFRA_SSH_HOST"],
            "ansible_ssh_private_key_file": str(key),
            "ansible_ssh_common_args": (
                f"-o UserKnownHostsFile={shlex.quote(str(known_hosts))} "
                "-o StrictHostKeyChecking=yes -o IdentitiesOnly=yes"
            ),
        }
        return subprocess.run([*command, "--extra-vars", json.dumps(overrides)],
                              check=False).returncode


if __name__ == "__main__":
    try:
        sys.exit(run(sys.argv[1:]))
    except (ValueError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
