"""Turn a TLC counterexample into a list of gate names: the `glog` variable of its last state."""
import re, sys
text = open(sys.argv[1]).read()
last = re.findall(r"/\\ glog = <<(.*?)>>", text, re.S)[-1]
print(",".join(re.findall(r'"([^"]+)"', last)))
