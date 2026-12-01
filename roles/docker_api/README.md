# Docker-api

This role should be provisioned on the Docker Swarm manager to install the `docker-api` server (= operate as a gateway to the Docker API).


## Requirements

* None

## Role Variables
* `scale_up_interval` (default `10s`)
* `golang_log_level` (default `error`)
* `scale_up_cooldown` (default `5m`)
* `scale_down_interval` (default `5m`)
* `scale_down_remove_non_empty` (default `false`)
* `admin_image` : used only for the feature o
* `precreate_volume`
* `docker_api_version`
* `web_docker_api_location`
* `authenticated_registries` : array of dicts with keys `address` / `username` / `password`; default :
```yaml
  - address: "{{ registry_address }}"
    username: "{{ registry_username }}"
    password: "{{ registry_password }}"
```
* `registry_address`: address of the main registry to pull images from
* `registry_username`: username of the main registry to pull images from
* `registry_password`: password of the main registry to pull images from
* `build_image`
* `env`
* `build_image_repository`
* `ceph_user`
* `ceph_pool`
* `ceph_service_name`
* `deploy_image`
* `smtp_username` : used for emails in case of deployment error
* `smtp_password`
* `smtp_server`
* `smtp_port`
* `smtp_from`
* `smtp_to`
* `s3_backend_access_key`
* `s3_backend_secret_key`
* `ovh_consumer_key`
* `ovh_application_secret`
* `os_username`
* `os_password`
* `autoscaling_state_base_url`
* `docker_api_back_url`, `docker_api_back_cluster_name`, `autoscaling_pull_token` (default empty): Go API 2.22 and later pull their autoscaled types from the back at startup, from `<docker_api_back_url>/internal/autoscaling/<docker_api_back_cluster_name>/compute-types`, for example `https://<public web host>/api`. The cluster name is the back's name for this cluster, and the token must equal `autoscaling_pull_token` on the web hosts (letters, digits, `-` and `_` only). Empty `docker_api_back_url`: nothing is pulled, and scale-down destroys nothing until the back pushes its list
* `exam_network_pool_size` (default `0`) and `exam_network_pool_subnet` (default `192.168.128.0/18`): same values as for the `docker_swarm` role. Above 0, the Go API config gets `ExamNetworkPoolSubnet` and each lab of a course that cuts internet access joins a free exam network of the pool; at 0 the Go API refuses such labs
* `caddy_lab_auth_url` (default empty): the Go API config gets `CaddyLabAuthUrl`, the back URL Caddy asks before serving a lab of a course that cuts internet access, so only the lab's owner gets in. The value is `https://<public web host>/api/lab-auth`: HTTPS, under `/api/` (any other path reaches the front, which answers 200 to everyone; the Go API checks for a 403 and refuses such labs). Empty: the Go API refuses such labs. Any other value stops the play (an invalid one would stop the Go API at startup). The Go API on each manager and the Caddy service call this URL over HTTPS, so they must reach the web host and trust its certificate (the web host's Let's Encrypt certificate does). Set it in a second run: the `web` and `full_setup` playbooks configure the Go API before the back, so first deploy the back and front with the owner check with the URL empty, then set it and rerun; set too early, every such lab answers 403 to its own owner. Labs already running keep no owner check until they restart, so set it outside exam hours
* `monolithic` (default `false`)

## Dependencies

None.

## Example Playbook

```yaml
---
- hosts: docker
  roles:
     - centralesupelec.mydocker.ceph-install
```
