# Changelog

## 2.5.0 — 2026-12-25

### Added
- Apps: Claude Code, Git + GitHub CLI and uv can be ticked under "Software" for a new container, or added to an existing one.
- One app is one short script in `apps/`; a new file there shows up in the menu by itself.
- `lxc_install_app.sh` and `lxc_create_base.sh --app NAME` (`LXC_APPS`).

## 2.4.0 — 2026-12-24

### Added
- A new container is shown as one overview: Enter creates it, a number changes just that line, `q` cancels. The same screen on the first and every later run.
- `install.sh`: install or update with one command.
- `tests/menu_test.sh`: menu tests on a fake Proxmox.

### Changed
- No "Is this right?" question after picking several items.
- "Add to a container": Enter without a choice goes back.
- Rarely used settings moved under "Advanced".

### Fixed
- End of input (Ctrl-D, closed pipe) no longer picks defaults or loops forever; the script stops.
- `all-lxc-update.sh` lists containers updated without a snapshot in the summary and notification.
- A failed template download or `pct set` / `pct reboot` in the menu is reported as a failure.

## 2.3.1 — 2026-12-03

### Removed
- `legacy/` with the old monolithic script (still available in the git history).

## 2.3.0 — 2026-11-02

### Fixed
- Menu crashed with "unbound variable" in "Custom" size and when deleting containers (the helpers' internal variables shadowed the caller's ones) — the helpers now use their own `_lxc_` prefix.
- A too small disk broke the NVIDIA/CUDA installation ("No space left on device", dpkg left half-configured).

### Added
- Multi-select shows what was picked and asks "Is this right?" (Yes / choose again).
- Short help line (ℹ) under every question.
- Disk check: the menu offers the recommended size for the chosen software (e.g. 24 GB for Docker + NVIDIA + CUDA); `lxc_install_nvidia.sh` checks the free space in the container and grows the disk (`pct resize`) before installing.
- In-container scripts first finish an interrupted dpkg run (`dpkg --configure -a`), so a failed run can simply be repeated.
- Yes/No questions are numbered too.

### Changed
- Deleting: running containers are stopped (shutdown, then stop if needed) before deletion; the list is confirmed by typing the number of containers.

## 2.2.0 — 2026-11-02

### Changed
- The menu works with numbers only: every question is a numbered list, several items can be picked at once (`1 3 5`, `2-4`), Enter takes the default. Main menu: new container, add to a container, update, delete, saved settings — it returns to the main menu after each action.
- New container: show the saved settings → Enter creates it; "Change settings" walks through template, storage, size presets (Small/Medium/Large/AI/last used/custom), network, users, password, type, SSH key and a checklist of extras.
- GPU in Docker is automatic: the NVIDIA module enables it when Docker is present, the Docker module enables it when the NVIDIA driver is present (`lib/ct/nvidia_docker.sh`, verified with a test container).

### Added
- Shared AI folder is saved (`AI_CORE_PATH`) and mounted from the host at the same path automatically; every host folder ever used is offered again as a checklist (`KNOWN_MOUNTS`).
- Add Docker / Portainer / NVIDIA to an existing container in one step (multi-select); Portainer is updated when already installed.
- Update only chosen containers; delete several containers at once (`lxc_destroy.sh` accepts multiple IDs).
- "Saved settings" screen to view or forget `.lxc_defaults`.

## 2.1.0 — 2026-11-02

### Added
- `lxc_install_nvidia.sh`: NVIDIA GPU passthrough (one or more GPUs, `devN` entries), user-space driver with the host version (auto-detected or pinned), driver installer cached in `/var/cache/lxc-scripts/nvidia`, CUDA toolkit matched to the host driver (`auto`/`latest`/`none`/`X.Y`), dev packages + NCCL for the same CUDA, NVIDIA Container Toolkit for Docker (`no-cgroups` for LXC), `AI_CORE` paths in `/etc/profile.d/ai-core.sh` with a `~/.cache/huggingface` link, `uv` + `huggingface_hub`, Hugging Face token. All choices are saved in `.lxc_defaults`.
- `lxc_create_base.sh --nvidia` (+ `--nvidia-driver`, `--nvidia-gpus`, `--cuda`, `--nvidia-docker`, `--ai-core`, `--uv`, …); the GPU devices are added at creation time, so no extra restart is needed.
- Menu: quick mode (all saved settings, only CTID + hostname), default hostname `lxc-<CTID>`, NVIDIA questions, menu item for NVIDIA in an existing container. Every answer is saved, including template, SSH key, mounts and extras.
- `--expire-password`: optional forced password change at the first login.

### Changed
- The default password is `123456` again for root and all users (Enter in the menu) — practical for many local test containers; a custom password is still possible.
- `.lxc_defaults` is updated in place (`update_kv_file`), so the menu and the NVIDIA module share it.

## 2.0.0 — 2026-11-02

### Fixed
- Empty `id_ed25519.pub` in the repository made the default run fail **after** the container was created. The file is no longer tracked and keys are validated before `pct create` (and passed via `--ssh-public-keys`).
- An empty username still created the user `user` (`${LXC_USER:-user}`); declining the SSH key still injected the host key. Empty now really means "none".
- `all-lxc-update.sh` snapshot rotation never deleted anything (the tree output of `pct listsnapshot` was parsed by column).
- A failure after `pct create` left a half-configured container; it is now removed (or kept with `--keep-on-error`).
- Passwords were embedded in shell strings (breakage / command injection) and visible in `ps`; now set via `chpasswd` on stdin.
- No wait for network after start; `apt` without `noninteractive`; `locale-gen` before `locales` was installed; duplicate `locale.gen` line; the final `timedatectl | grep` could abort the script.
- "yes" created a privileged container (only `y` was accepted).
- CTID check ignored VMs and other cluster nodes; numbers, storage, bridge and usernames were not validated.
- `.lxc_defaults` was sourced (code execution); it is now parsed.
- Docker install did not check `nesting`/`keyctl` or a stopped container; Portainer failed when it already existed.
- `all-lxc-update.sh`: templates and locked containers are skipped, DNS-based network check instead of TCP to 1.1.1.1, lock against parallel runs, summary and non-zero exit code on errors.
- Wrong paths and a non-existent script in help texts; README did not match behaviour.

### Added
- `lib/common.sh` shared library, `lib/ct/*.sh` in-container scripts.
- `lxc_create_base.sh` options for everything (`--help`), `--dry-run`, static IP/gateway/IPv6/VLAN/DNS/firewall, tags, onboot, swap, TUN/GPU passthrough, bind mounts, key-only SSH, unattended-upgrades, `--docker`/`--portainer`, automatic template download, host timezone.
- Menu: next free CTID, lists of templates/storages/bridges/SSH keys, template download, advanced options, summary with confirmation, profiles, hidden password input with random password generation, update and delete actions.
- Docker log rotation, Portainer `lts` + `--update`, `--http`/`--edge` ports.
- `all-lxc-update.sh`: config file, `--only/--exclude`, `noupdate` tag, Alpine, Docker Compose updates, `pct fstrim`, reboot-required detection, ntfy/e-mail notification.
- `lxc_destroy.sh`, logging to `/var/log/lxc-scripts/`, `.gitattributes` (LF), ShellCheck CI, profiles.

### Changed
- Default template is the newest local Debian; missing templates are downloaded.
- Old monolithic `create_lxc_docker_portainer.sh` moved to `legacy/`.
