#!/bin/sh
# Runs "sshd -T" (show effective config) or "sshd -t" (test config) the way
# the service would run sshd. Used by the ssh_pqc role.
#
# - Adds the service's extra options from its environment file, because "-o"
#   on the command line beats every config file.
# - If sshd has no host keys yet (Fedora/RHEL create them on first start, so a
#   never-started sshd has none), retries with a throwaway key. The key only
#   lets sshd start up for the check. It has no effect on the algorithms.
#
# Usage: sshd-check.sh -T|-t
set -u
mode=${1:?usage: sshd-check.sh -T|-t}

opts=
if [ -r /etc/sysconfig/sshd ]; then
    # shellcheck disable=SC1091
    . /etc/sysconfig/sshd
    opts=${OPTIONS:-}
elif [ -r /etc/default/ssh ]; then
    # shellcheck disable=SC1091
    . /etc/default/ssh
    opts=${SSHD_OPTS:-}
fi

# $opts is unquoted on purpose: it holds several arguments.
# shellcheck disable=SC2086
if out=$(sshd "$mode" $opts 2>&1); then
    printf '%s\n' "$out"
    exit 0
fi

case $out in
    *"no hostkeys available"*) ;;
    *) printf '%s\n' "$out" >&2; exit 1 ;;
esac

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
ssh-keygen -q -t ed25519 -N '' -f "$tmp/hostkey" || exit 1
# shellcheck disable=SC2086
sshd "$mode" $opts -h "$tmp/hostkey"
