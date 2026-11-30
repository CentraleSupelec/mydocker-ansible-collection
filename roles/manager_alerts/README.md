# manager_alerts

Two mail alerts that run from root's cron on the swarm managers. Both are off by default. They are installed on every manager, and only the swarm leader runs them, so a swarm mails once. Each manager keeps its own state: when the leadership moves, the new leader mails again about labs still open and services already reported that day.

| Variable | Default | Alert |
| --- | --- | --- |
| `manager_alerts_open_labs` | `false` | Every 30 minutes, probes every published TCP port of every running service. Mails when a lab serves JupyterLab, VS Code (code-server, openvscode) or a VNC desktop without a password or token. A lab mails once, and again only after it was found closed and opened again. |
| `manager_alerts_permission_denied` | `false` | Every 5 minutes, reads the logs of student services. Mails when one logs `Permission denied`, `PermissionError`, `EACCES` or `Errno 13`, naming student, course and image, at most once a day per service. |

The open-lab alert does not see: labs reachable only through a reverse proxy hostname (no published port), Jupyter under a base URL, servers that speak TLS on their port, a raw VNC port, websockify on a path other than `/websockify`, and VNC security types other than None.

## Turning an alert on

In the inventory, next to the `smtp_*` account the back already uses:

```yaml
manager_alerts_open_labs: true
manager_alerts_permission_denied: true
manager_alerts_mail_to: [admin@example.org]       # default: smtp_to
manager_alerts_admin_url: https://mydocker.example.org/admin   # optional, links in the mail
```

Then run the `swarm` or `full_setup` playbook. Add `-e manager_alerts_send_test_mail=true` once to check that mail arrives.

Setting a variable back to `false` removes its cron line; the scripts stay and do nothing.

If a manager already runs a copy of either script installed by hand, remove that cron line before turning the alert on, or every alert arrives twice. The role only manages its own lines, named `mydocker open-lab alert` and `mydocker permission-denied alert`.

## Mail

The role installs msmtp as the local `sendmail` and points it at `smtp_server`, `smtp_port` and `smtp_from`, with `smtp_username` and `smtp_password` unless `smtp_auth` is false, and STARTTLS unless `smtp_starttls` is false (then a plain connection), as the back reads them. Mail cron sends to `root`, such as a script's error output, also goes to `manager_alerts_mail_to`.

The role stops instead of replacing an existing setup: a host whose `sendmail` comes from postfix or exim, or an `/etc/msmtprc` it did not write. Set `manager_alerts_install_msmtp: false` to use the existing mail transfer agent; check that it delivers outside the host, since Debian's default exim4 delivers locally only.

## Other variables

| Variable | Default | Meaning |
| --- | --- | --- |
| `manager_alerts_open_labs_push_url` | `""` | URL fetched after each complete open-lab scan, for a heartbeat monitor. Keep it in the vault. |
| `manager_alerts_open_labs_minute` | `*/30` | Cron minute field of the open-lab scan. |
| `manager_alerts_permission_denied_exclusions` | dbus `login1` and `timedate1` on webtop images | Rules added to the exclusions file; format in the script header. |
| `manager_alerts_dir` | `/opt/mydocker-alerts` | Scripts and their settings file `alerts.env`. |
| `manager_alerts_state_dir` | `/var/lib/mydocker-monitor` | State and the exclusions file. |

## Running a script by hand

As root on the leader, `DRY_RUN=1` prints the mail instead of sending it and writes no state. Variables set on the command line, such as `ALERT_EMAIL`, win over `alerts.env`:

```sh
DRY_RUN=1 /opt/mydocker-alerts/alert_on_open_labs.sh
DRY_RUN=1 /opt/mydocker-alerts/alert_on_permission_denied.sh
```
