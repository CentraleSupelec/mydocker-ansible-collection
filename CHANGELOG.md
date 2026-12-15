# Changelog
All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
this project does NOT adhere to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased
### Added
- `web` writes `go.app.fanout-deadline` from `web_go_fanout_deadline` (default `5s`): how long one cluster gets to answer the calls made to every cluster (connected users per course, active courses per user) before it is skipped. Clusters are asked one after the other. A back without the setting ignores it
- `exam_network_pool_size` (default `0`, off), `exam_network_pool_subnet` (default `192.168.128.0/18`) and `exam_network_pool_prefix` (default `mydocker-exam`): one manager creates that many internal /28 overlays labelled `mydocker_exam_pool`, the Caddy server joins all of them, and the Go API config gets `ExamNetworkPoolSubnet`, so each lab of a course that cuts internet access gets its own network and reaches neither the internet nor another lab. The pool only grows: the play fails if labelled exam networks exist beyond the size, 0 included. The play also fails while `caddy_internal_network` is set or a `caddy-internal` network exists (single network of the first no-internet version, same default range); the message gives the manual removal. Changing the size restarts Caddy (about 30 s for 200 networks). Needs Go API with `ExamNetworkPoolSubnet`. A run of the swarm play from an older collection detaches Caddy from them again
- `caddy_lab_auth_url` (default empty) on the docker_api hosts: the Go API config gets `CaddyLabAuthUrl`, so Caddy asks the back before serving a lab of a course that cuts internet access and only the lab's owner gets in. Value `https://<public web host>/api/lab-auth`. Empty: the Go API refuses such labs; any other value stops the play. The managers and the Caddy service must reach it over HTTPS with a trusted certificate. Set it in a second run, once the back and front with the owner check are deployed (the playbooks configure the Go API before the back), or every such lab answers 403 to its own owner. Labs already running keep no owner check until they restart, so set it outside exam hours. Needs Go API with `CaddyLabAuthUrl`
- `web_lab_auth_secret` (default empty) on the web hosts: the back signs the owner cookie of those labs with it (`app.labAuth.secret`); empty derives the key from `web_jwt_secret`. Changing it, or `web_jwt_secret` while it is empty, logs students out of their open no-internet labs until they reopen them. Letters, digits, `-` and `_` only (written raw into a Java properties file)
### Changed
- `no_internet_enabled` (0.41.0): set it only where `exam_network_pool_size` is above 0 and `caddy_lab_auth_url` is set on the docker_api hosts (instead of where `caddy_internal_network` is set), and only once the back and Go API with `noInternet` are live
### Removed
- `caddy_internal_network` and `caddy_internal_network_subnet` (0.41.0), replaced by the exam network pool (`exam_network_pool_size`, `exam_network_pool_subnet`, `exam_network_pool_prefix`). The play fails while `caddy_internal_network` is set or a `caddy-internal` network exists, and its message gives the manual removal; `caddy_internal_network_subnet` is ignored, remove it from the inventory

## 0.41.0
### Added
- `caddy_internal_network` (default empty, off) and `caddy_internal_network_subnet` (default `192.168.128.0/18`): the managers create an internal overlay network, the Caddy server joins it, and the Go API config gets `CaddyInternalNetwork`, for the labs of courses that cut internet access. Needs Go API with `CaddyInternalNetwork`. A run of the swarm play from an older collection detaches Caddy from it again
- `no_internet_enabled` (default `false`) in `config.js`: shows the course checkbox that cuts internet access. Set it only where `caddy_internal_network` is set, and only once the back and Go API with `noInternet` are live: an older back drops the field and the labs keep internet. Needs front with that checkbox

## 0.40.0
### Added
- `manager_alerts` role, run by the `swarm` and `full_setup` playbooks on the swarm managers, off by default. `manager_alerts_open_labs: true` mails when a running lab serves JupyterLab, VS Code or a VNC desktop without a password or token, which hands anyone who finds the port a shell as the student. `manager_alerts_permission_denied: true` mails when a student service logs a permission error, naming student, course and image, with benign desktop dbus errors excluded. Both mail `manager_alerts_mail_to` (default `smtp_to`) through msmtp and the `smtp_*` account, and refuse to replace an existing mail transfer agent
- `docker_api_back_url`, `docker_api_back_cluster_name` and `autoscaling_pull_token` (default empty): the Go API config gets `BackUrl`, `BackClusterName` and `BackToken`, and the back gets `autoscaling_pull_token`, so a Go API 2.22 or later loads its autoscaled types from the back at startup. Left empty, such a Go API destroys no worker on scale-down until the back pushes its list. The token takes letters, digits, `-` and `_` only (written raw into a Java properties file)

## 0.39.2
### Fixed
- `docker_swarm` stops the play, on every host, when the reverse proxy certificate and key on a `caddy_server` host are not a pair. Caddy rejected its whole configuration and served nothing on 443 while the swarm play ended green, and the `web` role's trust check only warned that the proxy was unreachable. It also stops when no `caddy_server` host of a swarm has the certificate and key files; a single host without them only gets a warning

## 0.39.1
### Fixed
- `docker_swarm` loads the reverse proxy certificate on Caddy's `https://` catch-all, so a name with no route gets the certificate and a 410. Before any lab existed, the handshake ended in `internal_error` and the `web` role's JVM trust check failed on a fresh install, which pushed operators to set `test_connection_disable_ssl_validation: true`
- `docker_api` pulls the rsync image as root. The `web` and `full_setup` playbooks failed on that task with `Permission denied` on the Docker socket when Ansible reused an SSH connection opened before `nickjj.docker` added the SSH user to the `docker` group

## 0.39.0
### Added
- `docker_swarm` mounts the NFS export of the FS backend when `docker_swarm_volume_fs_nfs_source` is set: fstab entry, Docker ordered after remote file systems, ready marker mandatory and created on the export only. Docker is restarted only when the root was not mounted before the run, so adopting an existing mount or rewriting its fstab line keeps running labs. The run stops, instead of hiding or moving data, when the root is mounted from another source, when local data sits under the mount point, when the plugin serves something other than the export, or when the plugin is not armed with the configured marker
### Fixed
- `web` writes `test_username` and `test_password` only when both are set, so the back starts without them (an empty value failed at startup with "Cannot pass null or empty values to constructor")
- `web` and `docker_api` install `unzip`, so the release archives extract on a fresh Ubuntu host (the extract task failed with "Failed to find handler")
- `web` enables the `thuv` service, so the back starts again after the web node reboots (on a fresh host it stayed disabled)
- `docker_swarm` defaults `manager` to the first `docker_swarm_manager` host, so a static inventory no longer fails at swarm join (only the Terraform `add_hosts` path set it)
- `docker_swarm` reads `docker_swarm_volume_upgrade` and `docker_swarm_volume_force_enable_timeout` as booleans, so `-e ...=false` no longer upgrades or force-disables the plugin
- `docker_swarm` stops, with the plugin enabled again, when a marker is configured but the plugin just installed or upgraded declares no `FS_READY_MARKER`, instead of leaving it disabled. Tags too old for `SHELL_TIMEOUT_SECONDS` (v1.3.0) are still refused earlier by the install or seed task, and Docker leaves such a plugin installed and disabled until a run with a supported pin and `docker_swarm_volume_upgrade: true` upgrades it
- `docker_swarm` creates the FS root with the configured `docker_swarm_volume_fs_root` instead of a hardcoded `/mnt/mydocker-fs`, and leaves it alone when it is an NFS mount
- `docker_swarm` defaults `caddy_event_throttle_interval` to `5s` instead of `1m`, so a new lab's URL works within seconds of launch (with `1m`, Caddy had no site for the lab for up to a minute: TLS error or no desktop). Installs that already set the value keep it

## 0.38.0
### Added
- Handle multiple go instances
### Fixed
- The sentry-cli check compares its return code explicitly, so the `web` play passes on ansible-core 2.19 and later

## 0.37.1
### Added
- `web` passes `support_email` to the front configuration, the address the front shows when a CAS or OIDC sign-in fails. Defaults to null, which shows the message without an address
- `web` checks, before the back is restarted, that the back's JVM trusts the certificate Caddy serves for environment hostnames, one probe per `reverse_proxy_url` of the Swarm managers. An untrusted certificate fails the run: otherwise no web environment ever reads as ready. An unreachable proxy only warns. Skipped when `test_connection_disable_ssl_validation` is true, and by `--skip-tags jvm_trust_probe`

### Fixed
- With `docker_swarm_seccomp_override`, the seccomp profile now lives in a systemd drop-in instead of an edit of the packaged `docker.service`, so a Docker upgrade no longer drops it. The role no longer restarts Docker for it: a new or changed profile takes effect at the next start of Docker, normally the next reboot

## 0.37.0
### Fixed
- `common` no longer restarts `docker` or `containerd` when apt upgrades them, so running containers survive. A permanent `policy-rc.d` and a needrestart drop-in defer the restart to the next reboot, and the run fails if a foreign `policy-rc.d` exists
- The reverse proxy's 410 for unknown hostnames now carries `Cache-Control: no-store`. Browsers cached it, so a student who opened an environment a moment before its route existed kept getting the 410 on every later click until a hard reload

## 0.36.0
### Added
- On-the-fly environments API service, created only when `on_the_fly_environments_image` is set

### Fixed
- `generate_inventory` now fails instead of templating an inventory in which two instances share a name. Ansible keeps only the last definition of a repeated host name, so such a pair became one host and the other server was left running and unconfigured, with the labels from its dropped line lost

## 0.35.1
### Added
- `go.app.max-inbound-message-size` in the back end configuration, `web_go_max_inbound_message_size`, default 16 MiB. The back end reads this property with no fallback, and the unit starts it with `--spring.config.location`, which replaces the packaged properties, so the service does not start unless the template carries the key

## 0.35.0
### Added
- Volume mounts

## 0.34.0
### Added
- Pass `--timeout` when enabling the mydockervolume plugin, on both the rbd and fs backends, with `docker_swarm_volume_enable_timeout` (default 120) and `docker_swarm_volume_force_enable_timeout` to apply it to already-installed hosts

## 0.33.0
### Added
- Remove tainted servers that have been stuck for too long

## 0.32.0
### Added
- Polling interval variables for front / back to poll active courses

## 0.31.0
### Added
- Load test user credentials

## 0.30.0
### Added
- Variables to specify event throttle interval and toggle event monitoring / toggle locking update function for custom caddy image 

## 0.29.0
### Added
- Variable to deactivate caddy process file

## 0.28.0
### Added
- Variable to specify caddy polling interval

## 0.27.0
### Added
- Monotlithic variable

## 0.26.0
### Added
- Variable to specify caddy-docker-proxy image name

## 0.25.0
### Changed
- List of flavor names that are gpu

## 0.24.0
### Added
- Added ignore_recent_last_start_date_in_seconds variable

## 0.23.0
### Added
- Added app name variable
- Added magic link expiration variable

## 0.22.0
### Added
- Add custom labels to nodes

## 0.21.0
### Added
- Add informations list to config.js template and default value

## 0.20.0
### Fixed
- Use swarm node id instead of hostname to select the target in a docker_swarm_init task

## 0.19.0
### Changed
- Set caddy server deployment mode to global and remove node selection based on role

## 0.18.0
### Added
- Redirection to documentation URL ([!25](https://github.com/CentraleSupelec/mydocker-ansible-collection/pull/25))

### Fixed
- Fix sudo on ssh key provisioning and remove ssh key provisioning from `swarm` playbook ([!23](https://github.com/CentraleSupelec/mydocker-ansible-collection/pull/23))

## 0.17.0
### Fixed
- Changed caddy to caddy_server in hosts template

## 0.16.0
### Changed
- Deploy caddy servers only on nodes with caddy_server label

## 0.15.0
### Changed
- Use caddy in ditributed mode (controller + servers)
- Add variable `cephfs_plugin` to allow setting the plugin URL
- Add 502 to `test_connection_error_codes` variable
- Avoid warnings in assert statement by changing `{{ item }}` to `vars[item]` 

## 0.14.0
### Changed
- use fully qualified names for roles and activate Datadog only if enable_datadog is set to true

## 0.13.0
### Changed
- Allow to upload files up to 3GB

## 0.12.0
### Changed
- Add Aristote Dispatcher reverse proxy from inside containers in the swarm
- Add variable for Websocket connections close delay

## 0.11.0
### Fixed
- Fix dd-java-agent URL

## 0.10.0
### Changed
- Add config for OIDC (`oidc_audience` / `oidc_issuer` / `oidc_idps` / `oidc_scope` / `auto_login`)
- Add config for custom logo and favicon. Put them in a `files/` directory next to your `inventory/` dir and set `logo_filename`/`favicon/filename` to `"{{ inventory_dir }}/../../files/myfile.png"`
- Allow empty `cas_base_url` to disable CAS login

### Fixed
- Fix if services exist in mode replicated-job or global-job

## 0.9.0
### Changed
- Add labels to caddy to fallback to status 410
- Add new `app.testConnectionScheduler.*` back-end settings

## 0.8.0
### Changed
- Add variable `docker_swarm_volume_upgrade` to allow plugin upgrade
### Fixed
- Fix caddy var in template

## 0.7.0
### Changed
- Upgrade Docker python SDK

## 0.6.0
### Changed
- Add variables for SSL wildcard certificates and reverse proxy main URL
- Add variable for default storage backend

## 0.5.0
### Changed
- Add timeout on post apt update dpkg-lock test

## 0.4.0
### Fixed
- Remove manual nvidia patch on `post_docker` as it is run on boot with udev rule and trigger a docker restart.

## 0.3.0
### Fixed
- Do not output server without ipv4 in generated inventory

## 0.2.0
### Fixed
- Fix for new output of openstack.cloud.server_info module
- Fix wrong handler name
### Changed
- Untaint servers in build state

## 0.1.0
Initial version
