# Executable namespace and service boot

## Objective

Asuro will launch applications and services by executable path. Built-in Pascal programs and regular WASM files will share the same VFS namespace and launch path. File dispatch identifies the format and the process loader creates the process. Ordinary service startup moves from boot callbacks to registry configuration. The kernel explicitly launches the registry and service controller to establish that configuration path.

This is a design for the implementation branch. The current boot manager, desktop launcher, and WASM runner remain the reference for existing behavior.

## Responsibilities

| Component | Responsibility |
| --- | --- |
| Boot manager | Initialize kernel facilities and explicitly dispatch `regd` followed by `svcd` at the registry bootstrap stage. |
| `proc.virtual` | Register built-in executable descriptors, publish their read-only VFS entries, and resolve those entries to native process entry points. |
| File dispatch | Resolve the executable path, inspect its magic header, and select the built-in or WASM format handler. |
| Executable format handler | Prepare the entry point and format-specific process state for the loader. |
| Process loader | Create the process, install its launch context and cleanup, make it runnable, and return its PID or a launch error. |
| `regd` | Discover and load the registry database, mount `/cfg`, and publish registry discovery completion. |
| `svcd` | Wait for registry discovery, verify the mount, read service configuration, and start enabled services in dependency and boot-priority order. |
| Desktop, terminal, Files | Pass executable paths to the common launch path. The desktop reads its app menu entries from a registry endpoint. |

## Executable namespace

The ISO assets provide `bin/app/` and `bin/svc/`. Boot exposes them under `/bin` so a regular executable placed in either ISO directory appears at the corresponding runtime path. Each directory also lists the read-only virtual executables registered by `proc.virtual`. Consumers open and enumerate the resulting namespace through the VFS.

Paths are flat within each executable directory for this design. The Events and Registry diagnostic apps use `/bin/app/eventdbg` and `/bin/app/registrydbg`. Service examples include `/bin/svc/regd`, `/bin/svc/svcd`, and `/bin/svc/dhcpd`. A name collision between an ISO executable and a built-in at the same path is a **boot image error**. Boot must report the conflicting path and reject the image.

### Layered view of `/bin`

The reusable `layerfs` driver combines backing directories from multiple volumes at a VFS mount. A view can also include registered virtual entries. Each view has its own mount point, backing directory criteria, volume selection, and priority layer. The first instance exposes `/bin` and combines shared directories such as `svc`, `app`, and `cmd`. A future `/documents` view could combine documents directories from selected volumes using the same driver. Backing volumes remain accessible at their original paths.

Registry configuration is per view and can include or exclude volumes from that view. Changing the selection for one view does not change the other views. The `/bin` instance needs bootstrap defaults because the registry executable lives there. Those defaults discover root `bin/` directories on mounted volumes and use the boot layer as the priority layer. Once the registry is available, the view can use its configured volume selection and priority layer.

| Example source | Path in the layered view |
| --- | --- |
| `/disk/ISOIMAGE/bin/` | `/bin/` |
| `/disk/vol1/bin/` | `/bin/` |
| Virtual service entries | `/bin/svc/<name>` |
| Virtual application entries | `/bin/app/<name>` |
| Virtual command entries | `/bin/cmd/<name>` |

The driver starts after filesystems have loaded and discovers eligible backing directories on mounted volumes. The `/bin` instance automatically includes every volume with a root `bin/` directory. The boot layer has priority by default, followed by the other layers in volume discovery order. Boot assembles the view before dispatching `regd`. The ISO mount script continues to expose `/sys` and leaves `/bin` to `layerfs`. Lookup preserves the identity of the selected entry so the native handler can verify a registered built-in after resolving a path through `layerfs`.

The priority layer wins conflicts between backing entries and is also the destination for writes. If a file and a directory share a path, the higher-priority entry determines the visible type. Built-in executable paths are reserved across all layers. A non-ISO backing entry that collides with a built-in is reported and the built-in remains visible. An ISO collision is a boot image error.

The default priority layer for `/bin` is the read-only boot layer, so writes through `/bin` make no changes by default. Once `/cfg` is available, the `driver.layerfs.bin` registry configuration can select a priority volume by its `/disk/<volume>` path. If that volume is unavailable, the view falls back to the boot layer and writes make no changes. When a file that exists only on a lower read-only layer is opened for modification, `layerfs` copies it to the writable priority layer and applies the change there. Future reads see that copy because the write destination also has lookup priority. The original file stays on its backing volume.

The desktop reads its app menu from `/cfg/asuro/driver/video/desktop/applications/`. Tasks remains a window-manager applet and does not receive an executable entry or a registry app-menu entry.

### Built-in descriptors

A descriptor associates a canonical executable path with a process entry point, display name, and instance policy. Registration conceptually looks like `proc.virtual.register('svcd', @EntryPoint, '/bin/svc/svcd')`. The example describes the API's responsibility. It does not fix the final Pascal signature.

Each built-in executable file contains only a versioned magic header. File dispatch uses that header to select the built-in format handler. The handler uses the canonical path to look up the descriptor and verifies that the resolved file is the registered virtual entry. Header bytes and the basename alone are insufficient to identify a native entry point. Copying a header into a regular file cannot turn that file into a built-in executable.

### Process entry point

Built-in applications and services use the existing `TProcessEntryPoint` contract.

```pascal
procedure EntryPoint(context : PProcessContext);
```

The loader invokes this body in the new process after launch setup. The entry point performs the application's or service's runtime work. Registration publishes an executable and does not start it. The migration removes launcher wrappers whose only responsibility is spawning their own process. It also separates one-time kernel setup from workers that can start independently. For example, the graphics timer hook must remain a one-time operation when the `gfxd` worker is moved to the loader.

## Launch flow

1. A caller supplies an executable path and its launch inputs to file dispatch. Callers include the boot manager, `svcd`, the desktop, the terminal, Files, and `netd` when it needs DHCP.
2. File dispatch resolves the path through the VFS, reads the executable header, and delegates to the matching format handler. Built-in preparation resolves the native descriptor. WASM preparation uses its existing magic and prepares the runner state.
3. The loader creates the process in a non-runnable state. It sets up arguments and standard I/O, attaches the prepared state and cleanup, and preserves whatever process identity the launch contract requires.
4. The loader makes the fully prepared process runnable and returns its PID. A failed launch returns an error and releases partial setup. A successful launch means a process exists. Service readiness is signalled separately.

This reuses the process manager's suspended-creation mechanism. Today the WASM runner creates its process before attaching I/O and cleanup. Moving creation into the loader lets both formats use the same ordering. Existing document-opening handlers can continue to use file dispatch during the executable migration.

## Boot stages

![Asuro boot sequence from kernel initialization to managed service startup](executable-services-boot.svg)

| Stage | Work | Completion condition |
| --- | --- | --- |
| Kernel initialization | Run existing boot-manager initialization for the process infrastructure, VFS, event bus, storage, and hardware drivers. Keep kernel initialization callbacks for actual kernel setup. | Required facilities are available for publishing and opening executable paths. |
| Executable publication | Expose the ISO's `bin` directories, publish built-in executable nodes through `proc.virtual`, check path collisions, and register the built-in format handler. Initialize the WASM handler before a WASM executable is launched. | The kernel can resolve and dispatch `/bin/svc/regd` and `/bin/svc/svcd` without using `/cfg`. |
| Registry bootstrap | Replace `regd`'s direct boot registration with a boot-manager step at the same point, after the storage-volume mount pass. Dispatch `/bin/svc/regd` explicitly. | The loader returns the registry PID. The kernel panics if the launch fails. |
| Controller bootstrap | After dispatching `regd`, dispatch `/bin/svc/svcd` explicitly. This launch is independent of the service catalog. | The controller has a PID and can wait for discovery when it runs. Failure to launch the controller halts the system. |
| Registry handoff | In scheduled process context, `svcd` subscribes to the retained registry discovery event, waits for it, and verifies that `/cfg` mounted successfully. | Successful mount allows catalog reads. Registry failure triggers a kernel panic independently of `svcd`. |
| Managed startup | `svcd` reads `/cfg/asuro/services/`, validates the configured entries and their dependencies, then dispatches services as they become eligible. | Services are launched in the configured order and dependents proceed once their prerequisites report readiness. |

### Bootstrap ordering

Today the registry boot entry depends on `driver.storage.vol.mount`. The replacement boot step retains that prerequisite and also requires the executable namespace and built-in dispatch handler. The kernel launches `regd` first and `svcd` second. The boot callback does not wait for either worker to do scheduled work. In the current kernel, `boot.mgr.run` finishes before the idle path enables normal preemptive scheduling.

When scheduled, `regd` runs the registry discovery and mount path. `svcd` waits through `/dev/event` for the retained `svc.regd:discoveryComplete` topic and verifies `/cfg` before reading the service catalog. Discovery completion can be delivered live or replayed if the registry finishes before the controller subscribes.

The registry is a core OS component. Failure to launch `regd`, failure to mount `/cfg`, or an unexpected registry process exit causes a kernel panic. The fatal path is independent of `svcd` and event delivery. A baked-in baseline database remains future work.

The two kernel launches are the only service bootstrap exceptions. Both use the ordinary executable loader, and neither needs a catalog entry to start.

## Service catalog and readiness

The VFS location is `/cfg/asuro/services/`, corresponding to the `/asuro/services/` subtree in the registry database. Each service record identifies its executable and has an enabled setting and boot priority. Services can declare explicit dependencies under `dependencies` to wait for their prerequisites' readiness events.

Every service is expected to publish a readiness event once the facilities it provides are usable. The service migration must define that condition for each service and add the missing publications for `gfxd`, `cfgd`, and `usbd`. The registry bootstrap continues to use its distinct discovery-completion event and an explicit check that `/cfg` mounted.

The controller first determines which services are eligible. A service with prerequisites becomes eligible after the controller receives each prerequisite's configured readiness event. Among eligible services, the lowest boot-priority number starts first. Equal priorities are ordered by service ID. The priority used by the process scheduler is a separate concern.

The existing network services illustrate the distinction. `netd` can report that its protocol endpoints are usable while the network is still negotiating a lease. A dependent such as `dnsd` can wait for `svc.netd:ready`. The controller needs to register the relevant subscriptions before a prerequisite can publish. Retained ready events also allow subscribers that arrive after publication to observe readiness. Malformed entries, unavailable executables, missing or disabled prerequisites, dependency cycles, and failed prerequisites need clear diagnostics. The catalog encoding and detailed failure reporting policy are open decisions.

### Demand-started DHCP

`dhcpd` moves to `/bin/svc/dhcpd`. `netd` continues deciding when to start or stop it from carrier and DHCP policy. It launches the executable through file dispatch, tracks the returned PID, and supervises it as it does today. The migration must preserve the relationship used to authorize the DHCP worker to open the exclusive lease endpoint. `svcd` does not take over that demand-start policy.

## Migration and verification

| Milestone | Verification |
| --- | --- |
| Publish executables and centralize launch | List ISO files and built-ins together under `/bin`. Confirm a colliding image is rejected. Launch one built-in app and an existing WASM example. Verify arguments, I/O, PID reporting, and cleanup. Verify a copied built-in header cannot select native code. |
| Move registry and controller into the executable namespace | Trace the two explicit launches, confirm controller startup with both live and replayed discovery, and exercise fatal registry startup failures. |
| Migrate ordinary services | Verify boot priority and readiness independently. Confirm an early-priority dependent waits for its prerequisite. Check that just one worker starts per configured service, and that DHCP still starts on demand and can apply and withdraw a lease. |
| Migrate desktop apps | Populate the desktop app menu from its registry endpoint and launch the selected executable through file dispatch. Verify that an executable under `/bin/app` appears in the menu only when configured there. Verify launch through desktop, Files, and terminal, including existing single-instance behavior. |

The refactor prepares the namespace and launch path for future WASM services. It includes no new WASM service. The existing WASM app runner provides the verification case. Writable installation and a baked-in baseline registry database are future work.

## Follow-on terminal overhaul

The executable namespace gives the terminal a path away from per-command registration. In the follow-on overhaul, the terminal will resolve a command name to an executable through the VFS and launch it through the same file dispatch and process loader used by other callers. Existing terminal command registration can coexist during the migration.

The terminal will look for commands under `/bin/cmd`. The ISO includes the corresponding `bin/cmd/` directory. The desktop app menu continues to use its registry endpoint. Search order and name resolution will be defined as part of the terminal overhaul.

The common loader's standard I/O contract gives the terminal a place to attach input, output, and error streams before a command runs. A future terminal can use that contract for file redirection. The terminal will own command-line parsing and redirection syntax. The current refactor establishes the launch and I/O handoff, with the shell behavior deferred to the terminal overhaul.

## Open implementation decisions

These details require agreement before they become part of the design.

- How `layerfs` verifies the identity of a registered virtual node.
- The per-view registry schema, including how include and exclude rules interact, how backing directories and volumes are identified, and when configuration changes take effect.
- Whether writes copy up from a lower writable layer as well as a lower read-only layer, and which VFS error represents a read-only priority layer.
- The exact descriptor and loader APIs, including launch error types and the representation and ownership of arguments and I/O.
- The exact catalog schema, dependency encoding, readiness deadlines, failure policy for dependents, and controller status surface.
- Where the kernel detects an unexpected exit of the bootstrapped `regd` process and invokes the panic path.

## Related documentation

- [Process management](processmanagement.md)
- [VFS event bus](event-bus.md)
- [Registry service](../src/svc/svc.regd.md)
- [WASM planning](wasm.md)
