#!/bin/sh
# dracut-emergency sources its hooks before it prints anything: from here on there is something to read on the TV
modprobe amdgpu 2>/dev/null || :
