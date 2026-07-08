# MakeProxy
[![Test](https://github.com/bougueil/make_proxy/actions/workflows/ci.yml/badge.svg)](https://github.com/bougueil/make_proxy/actions/workflows/ci.yml)

Fork of Erlang [make-proxy](https://github.com/yueyoum/make-proxy) for Elixir with supervisor, ipv6, Systemd, umbrella, telemetry.

`make_proxy` needs to be installed on a server (the proxy) and its clients.

---

### build
#### server
```
cd make_proxy
WORKER_TYPE=make_proxy_server MIX_ENV=prod mix build_release
```
#### client
```
cd make_proxy
WORKER_TYPE=make_proxy_client MIX_ENV=prod mix build_release
```

### umbrella
`make_proxy` may be part of an umbrella app (e.g. with phoenix) as a dependency.

Umbrella apps have 2 main benefits, improve the overall cpu efficiency (1 vm instead of 2 or more) and memory usage (phoenix and make_proxy share the same socket lib).

Add the dependency :      
```
{:make_proxy, git: "https://github.com/bougueil/make_proxy.git"}
```

Finally, add in config/config.exs :
```
config :make_proxy,
  make_proxy_server: [port: 7071, worker: MakeProxy.Worker.Server],
  make_proxy_client: [port: 7070, worker: MakeProxy.Worker.Client],
  worker: System.fetch_env!("WORKER_TYPE") |> String.to_atom()
```

### systemd

#### 🔐 Configure env variables :
First review the ./.env file.

- ERL_EPMD_ADDRESS=127.0.0.1
- MKP_KEY=1234567890abcdef   # must be 16 bytes*
- MKP_SERVER=127.0.0.1 # the distant server proxy address
- MKP_IV=bXlJVl9pc18xNl9ieXRlcw==

MKP_IV can be generated like this :

```
	"bXlJVl9pc18xNl9ieXRlcw==" = Base.encode64 "myIV_is_16_bytes"
```
where "myIV_is_16_bytes" is a 16 bytes string.

- MKP_MAX_CONNECTIONS=100	 # higher value for crappy websites
- MKP_MAX_ACCEPTORS=20		 # number of processes that accept connections

#### generate the systemd unit file with :
```
./setup-make_proxy-systemd.sh

```

#### 🔍 Verify `make_proxy` runtime

Check systemd service:

```bash
systemctl --user status make_proxy.service
```

Ensure `make_proxy` is listening either on port `7070` for client or port `7071` for server :

```bash
ss -ltpn | grep 707
```

#### prevent logout from stopping make_proxy.service

```bash
loginctl enable-linger $USER
systemctl restart systemd-logind
```
---

#### 🧼 Uninstall

To remove the systemd setup:

```bash
systemctl --user disable --now make_proxy.service
rm ~/.config/systemd/user/make_proxy.service
```

---

#### 🛟 Troubleshooting

If `make_proxy` isn't listening on 7070 or 7071:

```bash
journalctl --user -u make_proxy.service
```

To restart the service manually:

```bash
systemctl --user restart make_proxy.service
```

---

### fail2ban

fail2ban configuration: see the [jail.local](fail2ban/jail.local) fail2ban conf example and filter.

This fail2ban prevents unauthorized access to `make_proxy` server listening on public port 7071.

