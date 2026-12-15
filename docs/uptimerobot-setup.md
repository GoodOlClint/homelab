# UptimeRobot: monitoring from outside

UptimeRobot is a free outside service. It notices when the whole house or the cloud relay is offline, which monitoring inside the house cannot report.

The monitors are created by hand at [uptimerobot.com](https://uptimerobot.com), with alerts sent to its phone app:

| Monitor | Type | Target | Interval |
|---|---|---|---|
| Cloud relay | Ping | The relay's public address (`terraform -chdir=terraform output vps_reserved_ip`) | 5 minutes |
| Plex from outside | HTTP | `https://plex.<media domain>:32400/identity` | 5 minutes |
| Home network | Heartbeat | None; it waits for a signal from home | 1 minute |

Plex accepts only encrypted connections, so a plain `http://` check gets an empty reply.

## The heartbeat

A small Kubernetes job, `uptimerobot-heartbeat` in `kubernetes/monitoring/app.yaml`, calls the heartbeat address once a minute. If the calls stop, the house, its internet connection or the Kubernetes cluster is down.

To change the address, update `uptimerobot_heartbeat_url` in the Infisical folder `/monitoring`. The job picks it up on its own.
