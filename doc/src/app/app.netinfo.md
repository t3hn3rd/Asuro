# app.netinfo

`IFCONFIG` reads the MAC from `/dev/net/interface/e1000/mac` and address, gateway,
netmask and up state from separate files under `/dev/net/protocol/ipv4`. The
legacy `set` and `driver.net up/down` forms write the live configuration
control.

`ARP` lists `/dev/net/protocol/arp` and reads each MAC-named entry for its IPv4
address. `ARP <ip>` writes an IPv4 address to `/dev/net/protocol/arp/request`.
