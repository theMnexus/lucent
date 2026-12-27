#!/bin/zsh
set -e
N="$(cd "$(dirname "$0")/../.." && pwd)"; L=$N/build/dependencies; cd $N/native
F=(-O3 -DNDEBUG -DLIBRAW_NODLL -DUSE_JPEG -DUSE_JPEG8 -DUSE_LCMS2 -DUSE_ZLIB -std=gnu++23 -stdlib=libc++ -w -I$N/dependencies/LibRaw -I$N/dependencies/Little-CMS/include -I$L/LibRaw-cmake -I$N/dependencies/zlib -I$L/zlib -I$N/dependencies/libjpeg-turbo/src -I$L/libjpeg-turbo)
A=($L/LibRaw-cmake/libraw_r.a $L/liblcms2-tev.a $L/libjpeg-turbo/libjpeg.a $L/zlib/libz.a -framework Foundation)
c++ "${F[@]}" -c libraw/ahd_demosaic_parallel.cpp -o out/ahd_demosaic_parallel.o
c++ "${F[@]}" -fobjc-arc tests/RawHash.mm "${A[@]}" -o out/rawhash-serial &
c++ "${F[@]}" -fobjc-arc tests/RawHash.mm out/ahd_demosaic_parallel.o "${A[@]}" -o out/rawhash-parallel &
c++ "${F[@]}" -fobjc-arc tests/LoadImpact.mm "${A[@]}" -o out/load-impact-serial &
c++ "${F[@]}" -fobjc-arc tests/LoadImpact.mm out/ahd_demosaic_parallel.o "${A[@]}" -o out/load-impact &
wait
