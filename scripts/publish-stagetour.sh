#!/usr/bin/env bash
set -euo pipefail

[[ $# == 1 && "$1" =~ ^[a-f0-9]{40}$ ]] || { echo 'Usage: publish-stagetour.sh FULL_COMMIT_SHA' >&2; exit 64; }
release=$1
archive="/tmp/stagetour-$release.tar.gz"
[[ -s "$archive" ]] || { echo 'Stage Tour image archive is missing or empty' >&2; exit 1; }

python3 scripts/ansible.py ansible-playbook playbooks/site.yml --tags stagetour
python3 scripts/ansible.py ansible vps -m ansible.builtin.copy \
  -a "src=$archive dest=/srv/apps/stagetour/incoming/$release.tar.gz owner=root group=root mode=0600"
python3 scripts/ansible.py ansible vps -m ansible.builtin.command \
  -a "/usr/local/sbin/stagetour-release $release"
python3 scripts/ansible.py ansible-playbook playbooks/site.yml --tags caddy

page=$(curl -fsS --retry 8 --retry-all-errors --retry-delay 4 --max-time 15 https://stagetour.codictive.be/)
[[ "$page" == *'Road to Rock Legend'* ]] || { echo 'Stage Tour HTTPS check did not find the campaign' >&2; exit 1; }
echo "Verified Stage Tour $release at https://stagetour.codictive.be/"
