# 📂 Proxmox LXC Modular Automation

Bash scripts to quickly and safely create Linux Containers (LXC) on **Proxmox VE 8/9**, with optional **Docker** and **Portainer CE**, plus a maintenance script that updates all containers with snapshot rotation.

## ✨ Key Features

*   **✅ Validated before anything is created:** CTID (free cluster-wide, VMs included), hostname, users, numbers, storage, bridge, IP/VLAN/DNS, SSH key and template are all checked first. If setup fails afterwards, the unfinished container is removed automatically (or kept with `--keep-on-error`).
*   **🧾 One overview:** A new container is shown on one screen with sensible defaults. **Enter** creates it, a number changes that one line, `q` cancels. Text is typed only where needed (hostname, static IP, paths).
*   **⚡ Quick mode for test labs:** Every choice is remembered in `.lxc_defaults` — including the shared AI folder, host folders, SSH key and GPU settings. Next time: Enter (new container), Enter (create). Profiles in `profiles/` (`--profile docker`).
*   **👤 Optional users:** By default only `root`. Primary and extra users get `sudo` and the SSH key.
*   **🔑 One test password:** Every container gets `123456` for root and all users (Enter in the menu), so dozens of local test containers share one password. Change it before real use — or let the script force a change at first login (`--expire-password`). Another password only via `LXC_PASS`/`--password-file`, never on a command line. Optional key-only SSH (`--harden-ssh`) and unattended security upgrades.
*   **🌐 Networking:** DHCP or static IPv4 with gateway, IPv6, VLAN tag, custom DNS, Proxmox firewall.
*   **🧩 Extras:** Host timezone (`--timezone host`), autostart, tags, bind mounts, `/dev/net/tun` (Tailscale/WireGuard) and `/dev/dri` (GPU transcoding) passthrough, missing templates are downloaded.
*   **🎮 NVIDIA GPU:** Passes one or more GPUs through, installs the user-space driver in the **same version as the host** (detected automatically, or pinned), the newest **CUDA toolkit the host driver supports**, dev packages incl. NCCL, **GPU inside Docker automatically** (whenever the container has Docker — no matter whether Docker or the GPU was installed first), central AI paths (`AI_CORE` → `HF_HOME`, `TORCH_HOME`, `OLLAMA_MODELS` …) and `uv` + `huggingface_hub`. The driver installer is cached on the host and all choices are saved.
*   **🐳 Docker & Portainer:** Checks/sets `nesting`/`keyctl`, official Docker repo, log rotation, idempotent re-runs, Portainer `lts` in `/opt/portainer` with `--update`.
*   **📦 Apps:** Claude Code, Git + GitHub CLI and uv, ticked under "Software". One app = one short script in `apps/`; add your own file and it appears in the menu.
*   **🔄 Updates:** `all-lxc-update.sh` updates Debian/Ubuntu/Alpine containers, snapshot rotation, skips templates/locked/`noupdate`-tagged containers, optional Docker Compose updates, summary + ntfy/e-mail notification.
*   **🧪 Dry run & logs:** `--dry-run` everywhere; logs in `/var/log/lxc-scripts/`.

---

## 🚀 Getting Started

On the Proxmox host, as root:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/korodexios/lxc_create_sh/main/install.sh)"
```

It installs to `/root/lxc_create_sh` and offers to start the menu. Run the same command to update; saved settings and your edited profiles are kept. Later start: `/root/lxc_create_sh/0_lxc_create.sh`.

Or with git:

```bash
git clone https://github.com/korodexios/lxc_create_sh.git
cd lxc_create_sh
./0_lxc_create.sh
```

What a new container looks like before it is created:

```
=== Container 105 (lxc-105) ===
  1) ID / name    105, lxc-105
  2) System       debian-13-standard_13.1-1_amd64
  3) Size         2 CPU, 2048 MB RAM, 8 GB disk on local-lvm
  4) Network      vmbr0, DHCP
  5) Users        root
  6) Password     123456 (test password)
  7) SSH key      none
  8) Software     none
  9) Advanced     unprivileged

Enter = create, 1-9 = change, q = cancel:
```

Optional: put your SSH public key (`id_ed25519.pub` or `id_rsa.pub`) next to the scripts — the menu offers it, `.gitignore` keeps it out of git.

> Copying the scripts from Windows? Make sure they have LF line endings (`.gitattributes` enforces this for git checkouts).

---

## 🛠 Scripts

| Script | Purpose |
| :--- | :--- |
| `0_lxc_create.sh` | **Main menu.** New container, add Docker / Portainer / NVIDIA GPU to an existing one, update all or chosen containers, delete several containers at once, view/forget saved settings. `--profile NAME`, `--dry-run`. |
| `lxc_create_base.sh` | Creates and configures a Debian/Ubuntu container. Fully scriptable with options (`--help`). |
| `lxc_install_docker.sh` | Installs Docker Engine + Compose in an existing container. |
| `lxc_install_portainer.sh` | Installs or updates (`--update`) Portainer CE, data in `/opt/portainer`. |
| `lxc_install_app.sh` | Installs apps from `apps/` into an existing container (`--list`). |
| `lxc_install_nvidia.sh` | NVIDIA GPU passthrough + matching driver, CUDA, dev packages, Docker GPU, AI paths, uv. Re-run after a host driver update. |
| `all-lxc-update.sh` | Updates all containers with snapshot rotation and a summary. |
| `lxc_destroy.sh` | Deletes one or more containers (confirm by typing their count); skips protected containers. |
| `lxc_module_validation.sh` | Validation helpers (compatibility wrapper around `lib/common.sh`). |
| `install.sh` | One-command install / update on the host. |
| `tests/menu_test.sh` | Menu tests on a fake Proxmox (nothing is created). |
| `lib/common.sh` | Shared library: output, prompts, validation, container helpers. |
| `lib/ct/*.sh` | Scripts copied into and executed inside the container. |

---

## 🤖 Non-Interactive Use

All menu options exist as flags of `lxc_create_base.sh` (run `./lxc_create_base.sh --help`). The password is passed only via the `LXC_PASS` environment variable or `--password-file`; leave it empty to generate one.

```bash
# Debian 13 + Docker + Portainer, user "jan" with an SSH key, static IP (password 123456)
./lxc_create_base.sh \
    --user jan --ssh-key ~/.ssh/id_ed25519.pub \
    --size 16 --memory 4096 \
    --ip 192.168.1.50/24 --gw 192.168.1.1 \
    --onboot --tags docker --portainer \
    105 docker-lxc debian-13

# AI container: NVIDIA GPU, CUDA for the host driver, shared /mnt/ai_core, uv
./lxc_create_base.sh --user kleo --memory 16384 --size 32     --nvidia --cuda auto --ai-core /mnt/ai_core --mp /mnt/ai_core:/mnt/ai_core --uv     50016 ai-lxc debian-13

# See what would happen without changing anything
./lxc_create_base.sh --dry-run 106 test-lxc ubuntu-24.04

# Modules on their own
./lxc_install_docker.sh 105
./lxc_install_portainer.sh --update 105
./lxc_install_nvidia.sh 50016                 # GPU into an existing container (saved defaults)
./lxc_install_nvidia.sh --driver 570.172.08 --gpus 0,1 --cuda 12.8 50016
```

### NVIDIA notes

* The host must have a working NVIDIA driver (`nvidia-smi` on Proxmox). The container gets only the user-space part (`--no-kernel-module`), so its version must match the host exactly — `auto` takes it from `/sys/module/nvidia/version`.
* `--cuda auto` installs the newest `cuda-toolkit-X-Y` that is not newer than the "CUDA Version" the host driver reports. A pin in `/etc/apt/preferences.d/lxc-no-nvidia-driver` stops the CUDA repo from replacing the driver.
* After updating the driver on the host, run `./lxc_install_nvidia.sh <CTID>` again for every GPU container.

Environment variables `LXC_ROOTFS_STORAGE`, `LXC_ROOTFS_SIZE`, `LXC_CORES`, `LXC_MEMORY`, `LXC_SWAP`, `LXC_BRIDGE`, `LXC_IP`, `LXC_GW`, `LXC_IP6`, `LXC_VLAN`, `LXC_DNS`, `LXC_USER`, `LXC_EXTRA_USERS`, `LXC_PASS`, `LXC_SSH_KEY`, `LXC_TAGS`, `LXC_ONBOOT`, `LXC_TUN`, `LXC_GPU`, `LXC_MOUNTS`, … are still supported; options override them.

### Your own app

Create `apps/<name>.sh` (lower case, digits, `-`). The `# name:` line is the menu text; the script runs inside the container as root and gets the primary user as its argument:

```bash
#!/usr/bin/env bash
# name: htop
set -euo pipefail
apt-get -y -q update && apt-get -y -q install htop
```

Apps are not signed in or configured: no keys or tokens are copied into the container.

---

## 🔄 Automatic Updates

```bash
./all-lxc-update.sh --dry-run          # preview
./all-lxc-update.sh                    # update everything
./all-lxc-update.sh --only 105,106 --docker-update --fstrim
```

Settings live in `all-lxc-update.conf` (copy `all-lxc-update.conf.example`). To skip a container, give it the Proxmox tag `noupdate`.

Weekly cron job (`/etc/cron.d/lxc-update`):

```
0 4 * * 0 root /root/lxc_create_sh/all-lxc-update.sh >/dev/null 2>&1
```

---

## ⚠️ Security Notes

*   The default password `123456` is meant for test containers in a local network. Change it before a container is used for anything else: `pct enter <CTID>` → `passwd` (and `passwd <user>`), or create it with `--expire-password`.
*   Members of the `docker` group are effectively root inside the container.
*   Unprivileged containers are the default; privileged ones are marked in the summary.
*   Logs in `/var/log/lxc-scripts/` are readable by root only.

---

## 📝 License
MIT License. Free to use and modify for personal and production environments.
