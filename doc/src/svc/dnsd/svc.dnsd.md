# svc.dnsd

`dnsd` reads DNS policy from the registry after registry discovery.
When automatic mode is selected, it watches the active DHCP nameservers.
Otherwise it uses the saved manual list. DNS source is independent of
IPv4 address assignment.

| Registry key | Value |
| --- | --- |
| `/cfg/asuro/net/protocol/dns/automatic.bool` | Selects DHCP DNS when true. |
| `/cfg/asuro/net/protocol/dns/nameservers.txt` | Saved manual IPv4 nameservers. |

Network Settings edits these keys through **Use DHCP DNS** and **Manual
DNS servers**. The daemon watches the `/cfg` root and rereads its own
keys, including after writes made outside the Settings app.

| VFS file | Read | Write at offset zero |
| --- | --- | --- |
| `/dev/net/protocol/dns/source` | `automatic` or `manual` | Set the source. |
| `/dev/net/protocol/dns/nameservers` | Effective list, one address per line | Set the saved manual list. |
| `/dev/net/protocol/dns/manual-nameservers` | Saved manual list, one address per line | Set the saved manual list. |

Writes validate and save the setting to the registry. Manual list writes
accept comma- or whitespace-separated IPv4 addresses. They preserve the
selected source. The files support `AwaitChange`. Automatic mode returns
an empty effective list when there is no active DHCP DNS lease.

Any process can create domain label directories under `/dev/net/protocol/dns`,
such as `com/site/my`. Labels are displayed in lowercase. Creating
`com/site/my/@` queues an IPv4 lookup for `my.site.com`. Concurrent
callers share the result. Use `omCreate` to queue the lookup, acquire an
`omRead` handle to the same path, then close the creation handle. Wait and
read through the read handle. A read on the creation handle returns
`eWriteOnly`. A status-bearing read on a pending result returns `eNoFreeSlot`.
`AwaitChange` wakes when the results are ready. The file contains one
IPv4 address per line or a short error message.

`dnsd` removes expired files and keeps the label directories. Existing
handles can read the completed snapshot after normal expiry. A nameserver
change invalidates old results and wakes readers. Error results remain
visible for five seconds. Only the service removes lookup files.
See the [resolver](svc.dnsd.resolver.md) for the transport and retry policy.
