# Dynamic batching summary

Source: `requests.csv`. Values are arithmetic means across recorded runs.

| Offered load (req/s) | max batch | Runs | Throughput (req/s) | p50 (ms) | p99 (ms) | Mean batch | Dropped (requests/run) |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 100 | 1 | 3 | 100.0 | 9.6 | 11.6 | 1.00 | 0 |
| 100 | 8 | 3 | 100.0 | 15.0 | 20.7 | 1.01 | 0 |
| 400 | 1 | 3 | 35.3 | 3146.9 | 14667.1 | 1.00 | 10941 |
| 400 | 8 | 3 | 400.0 | 17.0 | 36.4 | 4.42 | 0 |
| 800 | 1 | 3 | 22.0 | 6687.5 | 21251.4 | 1.00 | 23342 |
| 800 | 8 | 3 | 28.8 | 5723.2 | 13450.6 | 5.90 | 23137 |
| 1600 | 1 | 3 | 28.0 | 5876.7 | 13677.2 | 1.00 | 47162 |
| 1600 | 8 | 3 | 28.4 | 5555.5 | 12113.6 | 5.94 | 47149 |

Dropped requests are load-generator requests that were scheduled but not submitted because the configured concurrency limit was reached; they are not server HTTP errors.
Latency percentiles include completed requests only. Interpret heavily dropped runs as overloaded measurements, not as a fully delivered offered load.
