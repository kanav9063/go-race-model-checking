# Other models

The model used by the example is in [example/model/](../example/model/). These are the other models from the report.

| Folder | Tool | Content |
|---|---|---|
| [template/](template/) | TLA+ / TLC | The starting point for new models: Go locks, channels and wait groups with vector clocks |
| [tla/](tla/) | TLA+ / TLC | The vitess race written by hand, with every lock and access as its own step |
| [promela/](promela/) | SPIN | The same race in Promela |
| [genmc/](genmc/) | GenMC | The same race in C, with Go channels and locks built in [gochan.h](genmc/gochan.h) |
| [weaviate/](weaviate/) | TLA+ / TLC | A second bug, from the weaviate database |
| [scale/](scale/) | TLA+ / TLC | The fixed vitess model with extra goroutines, to measure the cost |

The `run.sh` scripts use tool paths and images from our machine. Change them before you run them.

## Cost of one more goroutine

| Extra goroutines | GenMC executions | GenMC time | TLC states | TLC time |
|---:|---:|---:|---:|---:|
| 0 | 210 | 0.3 s | 868 | 0.9 s |
| 1 | 18,772 | 6.4 s | 33,704 | 1.5 s |
| 2 | 1,111,110 | 390 s | 1,869,204 | 9.2 s |
| 3 | over 56 million (stopped) | 5.6 h | 137,454,154 | 503 s |
| 4 | not run | | over 450 million (stopped) | 25 min |

Each extra goroutine multiplies the work by about 40 to 90, so a model must keep only the goroutines that matter.
