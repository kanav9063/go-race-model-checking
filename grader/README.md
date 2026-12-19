# The grading pipeline

This folder is for reading. The scripts need our bug images, and their paths are placeholders.

A fix gets a certificate only if it passes every step. One real failing run at any step refutes it.

| Step | What happens | File |
|---|---|---|
| 1. Model the patch | An LLM agent writes a TLA+ model of the fixed code | [GUIDE2.md](GUIDE2.md) (its instructions) |
| 2. Check again by machine | TLC, forced orders and the comparison with real runs are repeated without the agent | [g2.py](g2.py) |
| 3. Judge the work | Two LLM judges read the agent's full trace | [judges.py](judges.py) |
| 4. Hunt | Another agent tries to write a test that breaks the certified fix | [HUNT_GUIDE.md](HUNT_GUIDE.md), [hunt_prompt.txt](hunt_prompt.txt) |
| 5. Replay | Every failing test from the hunt is run again | [verify_e7.py](verify_e7.py) |

| Other file | Purpose |
|---|---|
| [fvg](fvg) | The command-line tool that the agents and scripts use to build, run and model check |
| [explore.py](explore.py) | The comparison without a model: pause the real code at each gate |
| [final.py](final.py) | Builds the result table |
