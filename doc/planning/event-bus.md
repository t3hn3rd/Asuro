# VFS event bus

Working draft. The event bus gives each endpoint one inbox for all of its subscriptions. Programs publish and receive topic names as strings through VFS handles. The first consumers are services waiting for registry discovery and components watching for settings changes.

The implementation mounts `/dev/event` and provides endpoint directories, publication and subscription files, retained replay, and immediate queue I/O. Registry discovery and Settings Apply publish through the bus. See the [filesystem driver](../src/driver/storage/fs/driver.storage.fs.event.md).

## Endpoint layout

Creating a directory under `/dev/event/` creates an endpoint and its three entries. For example, `gfxd` creates the following directory:

```text
/dev/event/svc.gfxd/
    pub/
    sub/
    queue
```

| Entry | Purpose |
| --- | --- |
| `pub/<local-topic>` | Public declaration under a flat directory. Once active, reading the file returns `retained` or `transient`. |
| `sub/<qualified-pattern>` | Subscription under a flat directory. Creating the file subscribes and removing it stops future delivery for that pattern. |
| `queue` | The owner reads fully qualified topic names and writes local topic names. |
| `overflow` | Appears when this endpoint loses an unread event to queue overflow. |
| `override` | The owner can create this empty marker to make the endpoint unowned for its remaining lifetime. |

Each process, application, driver, or service can create an endpoint subject to name ownership rules and resource limits. The owner manages declarations and subscriptions and opens the queue. Other callers can discover published topics through `pub/`. Use `/dev/event` consistently for the mount point.

An unowned endpoint allows any caller to perform operations normally reserved for the owner. It survives the creating process's exit and can be deleted by any caller. The marker lasts for the endpoint's lifetime. Publication declarations and resource limits still apply.

## Publication declarations

Creating `pub/<topic>` leaves the declaration **inactive**. It becomes active only after a complete, successful write of `retained` or `transient`. Reject malformed writes without changing the declaration. Until activation, writing that topic to `queue` fails. Activating a declaration does not publish an event.

Every queue write must name an exact, active local topic declared by that endpoint. The bus joins the owning endpoint name and the local topic with a single colon. Colons are reserved as the separator. Dots can appear on either side. The bus delivers the qualified string to subscribers.

| Step | Example |
| --- | --- |
| Publisher declares the local topic | `/dev/event/svc.gfxd/pub/display.mode.changed` |
| Consumer subscribes to the qualified name | `/dev/event/<consumer>/sub/svc.gfxd:display.mode.changed` |
| Publisher writes to `/dev/event/svc.gfxd/queue` | `display.mode.changed` |
| Consumer reads from `/dev/event/<consumer>/queue` | `svc.gfxd:display.mode.changed` |

The proposed v1 rule is to keep the policy fixed while a declaration is active. Removing it revokes permission to publish the topic and clears its retained state. Recreating it starts with an inactive declaration.

## Subscriptions and retained replay

A subscription can be created before the publisher exists or before its topic is active. Match the endpoint and topic independently. `*` matches zero or more characters on its own side of the colon. For example, `svc.*:*` matches all topics from endpoints beginning with `svc.`, and `svc.regd:setting.updated.video.*` matches descendants of the video topic. An exact subscription is required for the bare `svc.regd:setting.updated.video` topic. Overlapping patterns deliver at most one copy of a publication to an endpoint.

| Policy | Behaviour |
| --- | --- |
| `transient` | Deliver a successful publication to matching subscribers that already exist. |
| `retained` | Deliver a successful publication to existing subscribers and remember that the topic was published. A new matching subscription receives one replay of the topic name. |

Retention stores a published flag for the lifetime of the active declaration. A retained publication can be replayed even if there were zero subscribers when it was published. Before the first publication there is nothing to replay. The string-only queue has no placeholder record for an absent topic.

Install the subscription and enqueue any initial replay in the same synchronisation boundary as publication. Either the new subscriber observes the event live or it receives the replay. For a wildcard, replay matching retained topics that the endpoint was not already subscribed to through another pattern. The proposed initial rule is to fail subscription creation as a whole if its replay cannot fit in the inbox. This keeps a successful subscription from silently losing its initial replay.

Removing a subscription changes future routing. Already queued topic names remain readable. A publisher that exits loses its declarations and retention. Subscriptions in other endpoints can remain and match future publications from a replacement publisher with the same name. Existing queue handles stay bound to the endpoint instance they opened.

## Queue reads and writes

| Operation | Proposed behaviour |
| --- | --- |
| Write | Submit one complete local topic name. Validate the string and its exact active declaration before changing any queue or retained state. A successful write accepts that publication for routing. |
| Read | Return one complete qualified topic name and consume it only after successful delivery. An undersized buffer leaves the record queued. The async VFS read reports an error if it reaches the filesystem hook with an undersized buffer. |
| Read from an empty queue | Return zero bytes immediately. A zero-length read also returns zero bytes and never consumes a record. |
| Open a second read handle | Both handles drain the same inbox. Consumers that need independent delivery create separate endpoints. |
| Close a handle | Release the handle. The endpoint and its subscriptions stay in place. An immediate read leaves no pending read to cancel. |
| Endpoint removal or owner exit | Stop routing to the inbox and release its queues and declarations. |

Use offset zero for queue reads and writes. Each operation carries one ASCII name without a terminating NUL or newline. Endpoints and local topic names each allow up to 63 bytes. A 127-byte receive buffer fits any fully qualified name permitted by these limits.

The VFS async read already carries a `TError` and a byte count. Evaluate it for reporting buffer size and other errors. The synchronous read returns only a byte count. Verify dynamic directory creation and per-file open and close hooks, and ensure queue opens bypass ordinary file preloading. See the [VFS plan](vfs.md) and [VFS unit documentation](../src/driver/storage/driver.storage.vfs.md).

The event filesystem driver mounts itself directly after VFS boot registration runs. It routes events synchronously and is available before scheduled services start. The current `ReadFileAsync` returns success with zero bytes at the reported end of a file. That matches the empty-queue result. Check how the VFS obtains the next record size and whether size lookup and dequeue can race with publication or another reader. Queue reads complete immediately, so the endpoint has no waiting reads to cancel on close or process exit.

## VFS change wait

`AwaitChange` parks a scheduled process on one VFS handle. Queue reads still return immediately, including when empty. The API accepts the last observed revision and an optional monotonic deadline. It returns a status and updates the revision on success. See the [VFS interface](../src/driver/storage/driver.storage.vfs.md#directory-handles-and-change-waits).

| Handle | Condition that completes a wait |
| --- | --- |
| Event inbox | At least one record is readable, including records queued before the wait. Retained replay also makes the inbox readable. Another reader may take the record before the caller reads. |
| Directory | A successful committed mutation advances the watched revision. The registry filesystem supports `csSubtree` on `/cfg`. Other directory scopes require driver support. Several mutations can be reported by one changed revision. |

`OpenDirectory(path, error)` resolves the path and returns an opaque directory handle from the existing per-process descriptor table. For a mounted filesystem, the VFS can ask the driver for per-open state and release it when the descriptor closes. Opening `/cfg` resolves to the registry filesystem's root. Ordinary file reads and writes reject a directory handle. Directory listing continues to use its path API.

Change waits are opt-in. A filesystem must explicitly support waiting on the opened object and requested scope. `AwaitChange` returns `eNotSupported` when the driver provides no wait implementation for that combination, even if the directory can be opened. The driver defines the condition and signals when it changes. A watch handle stays bound to the opened directory instance and completes with closure when the directory or mount goes away.

The VFS currently offers `WatchDirectory` callbacks for exact directory paths. Those callbacks alone miss registry operations that commit directly in the service, including Settings batches. A `/cfg` subtree wait can use the registry's existing revision, with the registry waking waiters when a successful in-memory mutation advances it. A persistence save to `/sys/asuro.db` does not advance the `/cfg` revision.

For registry persistence, wait without a deadline while the current revision is saved. When a change arrives, start the existing one-second quiet period. Wait for another change or the deadline, and restart the deadline for each new revision. On expiration, save the observed revision. If another commit arrives during saving, the next wait sees the newer revision immediately. The existing delayed retry still applies after an I/O error.

Asuro already has `psAwaiting`. The scheduler skips processes in this state and VFS synchronous I/O uses it while awaiting completion. Check the readiness or revision, register the waiter, and set `psAwaiting` under the same lock. Release the lock before yielding with interrupts enabled. A publisher advances the condition and wakes the process through `psReady`. Recheck the condition after waking because process system messages can also wake a parked process. Close, endpoint removal, and process exit must unlink the registration. Timeouts must use a monotonic clock and compete with delivery for one result.

Start with one handle per wait. Multi-handle waits can follow when a consumer needs to combine sources. `gfxd` continues polling its queue between frames because it renders even when there are no settings events.

## Limits and overflow

Endpoint counts and name lengths are bounded. Declarations and subscriptions are allocated on demand and currently use list scans. Each endpoint's inbox is a bounded ring buffer. If a publication arrives at a full inbox, discard the oldest unread event, append the new event, and expose `overflow` in that endpoint's directory. Deliver to other matching endpoints as usual. For example, a full three-entry inbox containing `A`, `B`, and `C` holds `B`, `C`, and `D` after `D` arrives.

The `overflow` file stays observable even after the queue drains. Its contents and acknowledgement operation still need agreement. A configuration watcher can recover by rereading `/cfg`. A registry readiness consumer may have lost the only completion event, so it needs a replay or resubscription path. Removing and recreating a subscription must follow the same atomic replay rules. Test this case before depending on the bus at boot.

## Registry readiness and live settings

`svc.regd` declares a retained local topic `discoveryComplete` and publishes it once initial discovery finishes, including when the registry is unavailable. `gfxd` subscribes to `svc.regd:discoveryComplete` through the VFS. After consuming it, `gfxd` checks `/cfg` and applies defaults if needed. Mount the bus before registry discovery and let `gfxd` subscribe independently of whether the registry has published. See [registry startup readiness](../src/svc/svc.regd.md#startup-readiness).

`svc.cfgd` declares a transient `<section>.<item>.changed` topic for each configured menu item after registry discovery. A successful Settings Apply queues one event per changed menu item, even when several target keys belong to one control. Direct `/cfg` edits and rejected batches emit no Settings events. The deferred save to disk is independent of these notifications.

## Network publishers

Subscribe to topics as `publisher:topic`. Events carry topic names and may
be coalesced. Read the VFS for current state when subscribing or after
receiving a change event.

| Publisher | Topic | Policy | Meaning |
| --- | --- | --- | --- |
| `driver.net` | `ready` | Retained | The interface listing is available. |
| `driver.net` | `net.adapters.changed` | Transient | The interface listing has changed. |
| `driver.net` | `net.adapter.up`, `net.adapter.down` | Transient | Adapter carrier changed. Read the per-adapter `link` files for current state. |
| `svc.netd` | `ready` | Retained | Registry and protocol endpoints are available. |
| `svc.netd` | `net.adapter.selected` | Transient | The service attached to the configured adapter. |
| `svc.netd` | `net.ipv4.changed` | Transient | The effective address, netmask, gateway, or up state changed. |
| `svc.dhcpd` | `ready`, `stopped` | Transient | The DHCP worker opened its required endpoints or completed orderly shutdown. |
| `svc.dhcpd` | `dhcp.lease.acquired`, `dhcp.lease.renewed`, `dhcp.lease.lost` | Transient | The worker's lease update or withdrawal was accepted. Loss includes expiry, NAK, and orderly release. |
| `svc.dnsd` | `ready` | Retained | The resolver mount and its watches are available. |
| `svc.dnsd` | `dns.nameservers.changed` | Transient | The effective nameserver list changed. |

The network driver publishes from a scheduled process. Interrupt handlers
continue to signal the existing VFS carrier and packet watches. A forced
DHCP worker exit can be observed through the effective IPv4 and DNS state
changes when its lease session is revoked.

`gfxd` subscribes to `svc.cfgd:display.display-mode.changed` and `svc.cfgd:desktop.background.changed` before reading its initial configuration. It rereads `/cfg` when it receives an update. Topic strings carry no configuration values or commit revision. The GPU driver checks the registry revision around its reads of width, height, and colour depth to avoid mixing values from concurrent commits.

`gfxd` applies changes between frames using the existing GPU mode-switch callbacks and preserves the current wallpaper if the replacement cannot load. A separate outcome topic could tell Settings whether the requested mode became active. See the [graphics daemon](../src/svc/svc.gfxd.md#live-settings) and [Settings schema](../src/svc/svc.cfgd.md).

## Milestones and acceptance cases

1. **Prove endpoint and queue operations.** Verify VFS support for dynamic creation and live I/O. Test inactive, invalid, undeclared, and unauthorised publications. Test exact and wildcard routing, duplicate patterns, and independent inboxes through `test.harness`.
2. **Deliver registry discovery.** Test early and late subscriptions, a publication with no subscribers, replay racing with live publication, unavailable discovery, inbox overflow and recovery, and publisher restart. Verify endpoint cleanup on owner exit.
3. **Watch video configuration.** Confirm that a successful Settings Apply emits one event per changed control. A rejected batch or direct VFS edit emits nothing. Wire the wallpaper consumer and test that rapid updates converge on the latest wallpaper and a failed image load leaves the current wallpaper active.
4. **Apply live resolution.** Verify consistent reads of mode settings, a successful mode switch, and recovery after a failed switch. Agree how the Settings UI learns whether its requested configuration became active.

## Decisions for the next review

| Decision | Starting proposal |
| --- | --- |
| Queue string format | Review ASCII names, byte limits, and the offset-zero convention used in the implementation. |
| Declaration visibility | Inactive declarations appear under `pub/` and read as empty files. Active declarations expose their policy as text. |
| Ownership | Reserve system endpoint names for their owning services. Define how applications and drivers obtain names and who may subscribe. |
| Overflow recovery | Expose an `overflow` file when the ring overwrites an unread event. Decide how the owner acknowledges loss and replays retained topics. |
| Status-bearing reads | Prototype the existing async VFS path for short buffers and other errors. An empty queue returns zero bytes immediately. |
