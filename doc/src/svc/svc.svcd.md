# svc.svcd

The kernel dispatches `/bin/svc/svcd` after launching the registry. The controller waits for the retained registry discovery event, verifies `/cfg`, and applies the LayerFS configuration for `/bin` before reading its service catalog. It publishes retained `svc.svcd:ready` after preparing the catalog and its readiness subscriptions.

Each entry under `/cfg/asuro/services/<id>/` supplies `enabled.bool`, `path.txt`, `priority.u32`, and `event/ready.txt`. An optional `dependencies/` directory contains text values naming prerequisite service IDs. Among eligible services, the lowest boot priority starts first. Service ID breaks ties. A dependency becomes satisfied only when the controller receives the configured readiness event.

Service entries also expose `scheduler-priority.u8` and `single-instance.bool`. The process loader reads these fields at launch. Boot priority continues to control launch order.

The controller allows up to ten seconds for a launched service to report readiness. It kills a process that misses the deadline, reports the failure, and leaves its dependents unstarted. Unrelated services continue. A process that exits before reporting readiness also fails startup.

The boot catalog starts `gfxd`, `cfgd`, `netd`, `dnsd`, and `usbd`. DHCP remains demand-started by `netd` through file dispatch.
