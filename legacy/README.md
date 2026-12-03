# Legacy

`create_lxc_docker_portainer.sh` is the original all-in-one script. It is kept only for reference and is **not maintained** — it lacks the validation and fixes of the modular scripts (no CTID/hostname checks, password printed in clear text, Portainer data in the user's home).

Use `../0_lxc_create.sh` or `../lxc_create_base.sh --portainer` instead.
