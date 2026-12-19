# Extract a runnable .hz from a .hzt lesson: python3 tutorial/extract.py LESSON.hzt code|solution > out.hz
# then: hazel --built test out.hz  (INDET while the @code holes are open, PASS for @solution)
import sys,re
s=open(sys.argv[1]).read(); part=sys.argv[2]
sec=dict(re.findall(r'^@(\w+)\n(.*?)(?=^@\w+\n|\Z)', s, flags=re.S|re.M))
body=sec[part].rstrip()
lines=body.split('\n'); last=lines.pop()
print('\n'.join(lines)+'\n'+sec['test'].rstrip()+';\n'+last)
