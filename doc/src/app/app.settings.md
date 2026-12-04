# app.settings

Settings loads its catalog from `/cfg/settings` and groups controls by
section. Apply batches enabled edits through the registry filesystem and
posts the applied item IDs to the settings service.

The Network section shows the effective IPv4 address, subnet mask, and
default gateway alongside their labels. DHCP toggles control whether the
manual IPv4 and DNS fields can be edited. The adapter dropdown reads
`/dev/net/interfaces` and saves the selected adapter path in
`/cfg/asuro/net/interface.txt`.

See the [settings catalog format](../svc/svc.cfgd.md) for the metadata
used to define these controls.
