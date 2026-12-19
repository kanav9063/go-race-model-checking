# fvgate: force an order without hiding the race

Put a named gate before a line of Go code:

```go
fvgate.At("A.write")
node.childrenWatches = append(node.childrenWatches, c)
```

Then list the order in an environment variable. The goroutines pass the gates in that order.

```bash
FVGATE_SCHED=A.lock,A.write,T.read go test -race ./...
```

**Why not a mutex or a channel?** They add a happens-before edge between the goroutines. Go's race detector then
sees the two accesses as ordered and stops reporting the race. `fvgate` protects its own state with a pipe and raw system calls, which
the race detector does not see.

If the code cannot follow the order, for example because a lock blocks it, the gates do not wait forever.

| File | Used when |
|---|---|
| [fvgate.go](fvgate.go) | The code is built with `-race` |
| [fvgate_norace.go](fvgate_norace.go) | The code is built without `-race` |

[run_code.sh](../example/run_code.sh) copies the library into the Go installation of the Docker image.
