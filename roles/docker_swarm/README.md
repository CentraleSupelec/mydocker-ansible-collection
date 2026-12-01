# Docker-swarm-manager

This role should be provisioned on the every docker swarm node.

* disable workload scheduling on the manager
* add seccomp profile if `docker_swarm_seccomp_override` is set to `true`

## Requirements

None.

## Role Variables

* (default `2377`) `docker_swarm_port`: the port for the advertise address of the swarm
* (default `false`) `docker_swarm_seccomp_override`: whether to override seccomp configuration. The profile is set in the drop-in `/etc/systemd/system/docker.service.d/zz-mydocker-seccomp.conf`, so a Docker upgrade keeps it. The role never restarts Docker: a new or changed profile takes effect at the next start of Docker, normally the next reboot. Turning the override off later does not remove the drop-in
* (default `/opt/docker-seccomp`) `docker_swarm_seccomp_folder`: folder on which to store seccomp configuration
* (default `rbd`) `docker_swarm_volume_backend` : storage backend to use, either `rbd` for Ceph, or `fs` for filesystem
* (default `centralesupelec/mydockervolume:latest`) `docker_swarm_volume_plugin` : volume plugin to use
* (default `120`) `docker_swarm_volume_enable_timeout` : HTTP client timeout in seconds that dockerd applies to every volume driver call, passed to `docker plugin enable --timeout`. `docker plugin install` enables the plugin itself and has no such flag, so without an explicit enable the host inherits the daemon default and keeps it across daemon restarts. Under that default, concurrent volume creates were measured failing while the volumes were in fact created
* (default `false`) `docker_swarm_volume_force_enable_timeout` : set true for one run to re-enable the plugin with the timeout above on hosts that already have it installed. The current value cannot be read back, so this cannot be conditional; it briefly interrupts volume operations on every targeted host
* (default `brindster/docker-plugin-cephfs`) `cephfs_plugin` : cephfs plugin to use
* `ceph_user`
* `ceph_ips`
* (default `mydocker-{{ env }}`) `ceph_pool`
* `env` : used to name the default Ceph pool
* `registry_address` : used to push built images
* `registry_username` : used to push built images
* `registry_password` : used to push built images
* `gpu_type` : should be defined *only* for a node with a GPU. Can be either `dedicated` or `shared`. Value is used in role `centralesupelec.mydocker.gpu-pre-docker`
* `owner` : should be undefined for standard default Swarm nodes, and should otherwise match a technical identifier of a Compute Type in MyDocker Admin panel.
* (default `0`) `exam_network_pool_size` : number of exam networks, one per running lab of a course that cuts internet access. Each is an internal /28 overlay (no route out), so such a lab reaches neither the internet nor another lab. One manager creates the missing ones and the Caddy server joins all of them; changing the size restarts Caddy for every lab (about 30 s for 200 networks), so change it outside exam hours. The pool only grows: the play fails if labelled exam networks exist beyond the size, 0 included, and while a `caddy-internal` network of the first no-internet version remains. `0` turns the feature off: the Go API refuses such labs. Set the same size and range for the `docker_api` role, and `no_internet_enabled: true` for the `web` role to show the course checkbox. A run of the swarm play from an older collection, such as the deploy image of a worker-provisioning cycle, detaches Caddy from the networks again
* Operating note for exam networks: power off a worker that dropped out of the Swarm before removing it (`docker node rm`). A lab still running on a worker cut off from the managers could otherwise share its exam network with a lab started later
* (default `192.168.128.0/18`, 1,024 /28) `exam_network_pool_subnet` : IPv4 range the exam networks are carved from; it must not overlap another Docker network
* (default `mydocker-exam`) `exam_network_pool_prefix` : name prefix of the exam networks (`mydocker-exam-0`, `mydocker-exam-1`, ...)

## Dependencies

None.

## Example Playbook

```yaml
---
- hosts: docker_swarm

  roles:
     - docker-swarm
```
