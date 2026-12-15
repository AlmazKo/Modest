"""Generate the archived 100,000,021-byte XML workload on stdout."""
import sys

out = sys.stdout.buffer
out.write(b'<records>\n')
for i in range(1_000_000):
    out.write(b'  <record id="%07d" type="example"><name>benchmark item</name><value>0123456789</value></record>\n' % i)
out.write(b'</records>\n')
