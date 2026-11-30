# Events

Events subscribes to `*:*` through its own endpoint under `/dev/event`.
The table groups the most recent 96 observations by qualified event name.
It shows each name's last observation as an ISO 8601 timestamp from the
system clock and its count within that history, newest first.
Publisher and topic filters apply to the table. The chart
shows the last 24 seconds of observations across all topics.

Retained replays appear alongside live publications. An inbox overflow
indicates that some observations were lost. Closing Events releases its
subscription and history.
