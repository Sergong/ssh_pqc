# ssh_pqc

Ansible role that checks whether OpenSSH on each host uses post-quantum (PQ) key exchange and, on request, fixes it or undoes the fix.

Supported: Debian, Ubuntu, Raspberry Pi OS, Fedora 33+, RHEL-family 9+ (Alma, Rocky, RHEL), macOS and Windows (Win32-OpenSSH). Other OSes, including RHEL 8, are reported as `SKIPPED` and left alone.

## What "post-quantum" means for OpenSSH

- Only **key exchange** has PQ algorithms: `mlkem768x25519-sha256` (OpenSSH 9.9+, default from 10.0) and `sntrup761x25519-sha512` (8.5+, default from 9.0). Both are hybrids with X25519, so they are never weaker than classical key exchange. Key exchange is what "record now, decrypt later" attacks target.
- Ciphers are symmetric, and quantum computers don't break them. The role only narrows them to 256-bit AEAD ones (`ssh_pqc_harden_ciphers`).
- OpenSSH has no PQ host-key signatures yet, so there is nothing to change there.

The role asks each host's OpenSSH what it supports (`ssh -Q`) and what it really uses (`sshd -T`, `ssh -G`). It doesn't guess from version numbers. `sshd -T` gets the same extra options the service passes from `/etc/sysconfig/sshd` or `/etc/default/ssh`. If sshd has never been started and has no host keys yet, the check uses a throwaway key and creates none on the host.

## Usage

```yaml
- name: Audit and remediate OpenSSH post-quantum key exchange
  hosts: all
  gather_facts: true   # the role needs ansible_facts
  roles:
    - ssh_pqc

# Optional: one summary line per host
- name: Summary
  hosts: all
  gather_facts: false
  tasks:
    - name: Post-quantum SSH status per host
      ansible.builtin.include_role:
        name: ssh_pqc
        tasks_from: summary
```

```bash
ansible-playbook site.yml -K                               # audit only (default)
ansible-playbook site.yml -K -e ssh_pqc_remediate=true     # fix hosts that fail
ansible-playbook site.yml -K -e ssh_pqc_rollback=true      # undo the fix
ansible-playbook site.yml -K -e ssh_pqc_remediate=true --check --diff   # dry run
```

`--check` works. The read-only audit commands still run, so you get a real audit plus a dry run of what remediation or rollback would change.

Each host ends with an `ssh_pqc_result` fact (`status`, `detail`). The statuses are:

| Status | Meaning |
|---|---|
| `COMPLIANT` | Server offers PQ key exchange (and only allowed ciphers/MACs when hardening is on); client prefers PQ |
| `NON-COMPLIANT` | The detail lists what's wrong |
| `REMEDIATED` | Config written and confirmed in effect |
| `NOT CAPABLE` | OpenSSH too old for PQ (e.g. Debian 11, Ubuntu 20.04, macOS 11, older Windows builds): needs an upgrade |
| `ROLLED BACK` / `NOTHING TO ROLL BACK` | Result of `ssh_pqc_rollback=true` |
| `SKIPPED`, `NO OPENSSH` | OS not supported, or OpenSSH not installed |

In check mode, statuses that would change something are prefixed `WOULD BE`.

## Variables

| Variable | Default | Meaning |
|---|---|---|
| `ssh_pqc_remediate` | `false` | Change config on hosts that fail the audit |
| `ssh_pqc_rollback` | `false` | Undo the remediation. Can't be combined with `ssh_pqc_remediate`. |
| `ssh_pqc_strict` | `false` | Server offers **only** PQ key exchange. Locks out clients older than OpenSSH 8.5 and older PuTTY/WinSCP. The role refuses if the control node can't do PQ itself. |
| `ssh_pqc_harden_ciphers` | `true` | Server ciphers: `chacha20-poly1305`, `aes256-gcm`, `aes256-ctr`. MACs: SHA-2 encrypt-then-MAC |
| `ssh_pqc_manage_client` | `true` | Also make the host's ssh client prefer PQ. Keeps a classical fallback, so connections to old servers still work. |
| `ssh_pqc_upgrade_package` | `false` | Debian/Ubuntu and Fedora/RHEL: upgrade the installed openssh packages (apt/dnf) to the newest version in the current release first |
| `ssh_pqc_kex_pq`, `ssh_pqc_kex_fallback`, `ssh_pqc_ciphers`, `ssh_pqc_macs` | see `defaults/main.yml` | Algorithm lists, in order of preference. Only the ones a host supports are written. |

## What remediation changes

- **Debian/Ubuntu and Fedora/RHEL:**
  - Writes `/etc/ssh/sshd_config.d/00-pqc.conf` and `/etc/ssh/ssh_config.d/00-pqc.conf`. OpenSSH uses the first value it reads, and the `.d` directory is included near the top, so these win.
  - On Fedora/RHEL, `00-` also sorts before the crypto-policies include, so it overrides the system crypto policy **for SSH only**. While the file exists, `update-crypto-policies` changes don't reach sshd.
  - The server config is checked with `sshd -t` (an invalid one is removed), sshd is reloaded (open sessions stay up), and `sshd -T` confirms the settings are in effect.
- **macOS:**
  - Same two `00-pqc.conf` drop-ins. Recent macOS versions already include `sshd_config.d/*` and `ssh_config.d/*` at the top of their config (the role adds the line if not), and `00-pqc.conf` sorts before Apple's `100-macos.conf`.
  - No reload is needed: with Remote Login on, launchd starts a fresh sshd for every connection, and that sshd reads the new config.
  - OpenSSH ships with macOS, so `NOT CAPABLE` means updating macOS. A macOS update may replace Apple's SSH config files, so re-run the audit after a major update.
- **Windows:**
  - Edits `C:\ProgramData\ssh\sshd_config`, putting the settings before the first `Match` block. Adds a managed `Host *` block at the end of `ssh_config`, so per-host blocks above it keep their settings.
  - Validates a temp copy before replacing a file, keeps the original as `*.pqc-bak` (from before the first change; later runs don't overwrite it) and restarts sshd.

Removed compared with typical defaults (with `ssh_pqc_harden_ciphers: true`):
- **Key exchange:** DH group14 and group-exchange.
- **Ciphers:** aes128/aes192.
- **MACs:** umac, SHA-1, and SHA-2 without encrypt-then-MAC.

Clients that support none of the remaining algorithms, typically old Paramiko-based tools and embedded SSH stacks, can no longer connect. From a remediated host, old devices that only offer DH group14 may need a per-host `KexAlgorithms +diffie-hellman-group14-sha256` in `~/.ssh/config`.

## Rollback

`ssh_pqc_rollback: true` puts the SSH config back as it was before remediation, then re-audits:

- **Linux and macOS:** deletes the two `00-pqc.conf` drop-ins (and any `00-pqc.conf.*~` backup copies), checks the server config and reloads sshd (not needed on macOS). An `Include` line added by remediation is left in place, since it's harmless.
- **Windows:** restores `sshd_config` from `sshd_config.pqc-bak` and restarts sshd. Removes the managed block from `ssh_config`, or deletes the file if the role created it. Manual edits made to `sshd_config` after remediation are lost, because the whole file is restored from the backup.

Manual undo on one Linux or macOS host:

```bash
sudo rm -f /etc/ssh/sshd_config.d/00-pqc.conf /etc/ssh/ssh_config.d/00-pqc.conf
sudo systemctl try-reload-or-restart sshd   # Fedora/RHEL; "ssh" on Debian/Ubuntu; nothing on macOS
```

## Requirements

- ansible-core 2.15+.
- Linux and macOS hosts: `become` (sudo) access. The role sets `become: true` only on the tasks that need it.
- Windows hosts: the `ansible.windows` collection (`ansible-galaxy collection install ansible.windows`) and a WinRM or SSH connection as an administrator.
- Fedora 44: if Ansible warns "Module invocation had junk after the JSON data" on become tasks, set `ansible_ssh_use_tty: false` for those hosts. Fedora 44 prints an invisible terminal escape sequence when a sudo session on a terminal ends.

## Testing

`test/test.yml` runs the role against localhost in check mode. CI does the same on Ubuntu and macOS, then remediates, reruns and rolls back for real on its throwaway VMs.

```bash
ANSIBLE_ROLES_PATH=.. ansible-playbook test/test.yml -i test/inventory --check --diff
ANSIBLE_ROLES_PATH=.. ansible-lint
```

## License

MIT
