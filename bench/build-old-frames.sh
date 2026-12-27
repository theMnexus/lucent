#!/bin/zsh
# Links the already built objects of the installed Lucent with OldFrames.cpp. Nothing in build is changed.
set -e
cd "$(dirname "$0")/../build"
python3 - <<'P'
import os,re,subprocess,shlex
N=os.path.dirname(os.getcwd()); R=re.search(r'^CMAKE_HOME_DIRECTORY:INTERNAL=(.*)$',open('CMakeCache.txt').read(),re.M)[1]
fl=open('CMakeFiles/tev.dir/flags.make').read().replace(R,N)
g=lambda k: re.search(r'^'+k+r' = (.*)$',fl,re.M).group(1)
subprocess.run(['nice','-n','10','c++']+shlex.split(g('CXX_DEFINES')+' '+g('CXX_INCLUDES')+' '+g('CXX_FLAGS'))+['-w','-fno-access-control','-c',N+'/bench/OldFrames.cpp','-o',N+'/bench/OldFrames.o'],check=True)
l=shlex.split(open('CMakeFiles/tev.dir/link.txt').read())
l=[N+'/bench/OldFrames.o' if a.endswith('src/main.cpp.o') else a for a in l]
l[l.index('-o')+1]=N+'/bench/old-frames'
subprocess.run(l,check=True)
P
