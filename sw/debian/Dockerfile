# KianV AION
# Initiated by Hirosh Dabui <hirosh@dabui.de>
# SPDX-License-Identifier: Apache-2.0

# Debian trixie riscv64 root filesystem for KianV AION (exported with docker export).
FROM --platform=linux/riscv64 debian:trixie
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      systemd systemd-sysv udev dbus kmod iproute2 iputils-ping ifupdown isc-dhcp-client \
      procps less vim-tiny nano ca-certificates openssh-server net-tools \
      e2fsprogs util-linux bsdextrautils file htop python3-minimal \
    && apt-get clean && rm -rf /var/lib/apt/lists/*
RUN echo "kianv-aion" > /etc/hostname \
 && printf '127.0.0.1 localhost\n127.0.1.1 kianv-aion\n' > /etc/hosts \
 && echo "root:aion" | chpasswd \
 && printf '/dev/mmcblk0p2 / ext4 defaults,noatime 0 1\n/dev/mmcblk0p1 /boot vfat noauto,nofail,noatime 0 2\n' > /etc/fstab \
 && printf 'auto lo\niface lo inet loopback\nallow-hotplug eth0\niface eth0 inet dhcp\n' > /etc/network/interfaces \
 && sed -i 's/^#\?PermitRootLogin.*/PermitRootLogin yes/' /etc/ssh/sshd_config \
 && mkdir -p /boot \
 && systemctl mask systemd-timesyncd.service apt-daily.timer apt-daily-upgrade.timer man-db.timer e2scrub_all.timer fstrim.timer \
      systemd-hwdb-update.service systemd-journal-catalog-update.service ldconfig.service \
      systemd-firstboot.service \
 && mkdir -p /etc/issue.d && printf "KianV AION - AION microarchitecture (RV64GC)\n\n" > /etc/issue.d/aion.issue \
 && rm -f /etc/ssh/ssh_host_*
# regenerate SSH host keys on first boot
RUN printf '[Unit]\nDescription=Generate SSH host keys\nConditionPathExists=!/etc/ssh/ssh_host_ed25519_key\nBefore=ssh.service\n[Service]\nType=oneshot\nExecStart=/usr/bin/ssh-keygen -A\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/ssh-keygen.service \
 && systemctl enable ssh-keygen.service
# grow the root filesystem to the whole partition on first boot
RUN printf '[Unit]\nDescription=Grow root filesystem\nConditionPathExists=!/var/lib/aion-growfs.done\n[Service]\nType=oneshot\nExecStart=/usr/sbin/resize2fs /dev/mmcblk0p2\nExecStartPost=/usr/bin/touch /var/lib/aion-growfs.done\n[Install]\nWantedBy=multi-user.target\n' > /etc/systemd/system/aion-growfs.service \
 && systemctl enable aion-growfs.service
# slow CPU (50 MHz): generous device/start timeouts
RUN mkdir -p /etc/systemd/system.conf.d \
 && printf '[Manager]\nDefaultTimeoutStartSec=600s\nDefaultDeviceTimeoutSec=600s\nDefaultTimeoutStopSec=60s\n' > /etc/systemd/system.conf.d/aion.conf
# slow CPU: login password hashing (yescrypt) takes long; console autologin for development
RUN sed -i 's/^LOGIN_TIMEOUT.*/LOGIN_TIMEOUT\t\t600/' /etc/login.defs \
 && mkdir -p /etc/systemd/system/console-getty.service.d \
 && printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin root --noreset --noclear --keep-baud 115200,57600,38400,9600 - ${TERM}\n' > /etc/systemd/system/console-getty.service.d/autologin.conf
# fast demo init (boot with init=/sbin/aion-demo, see scripts/sd_mode.sh)
COPY aion-demo /sbin/aion-demo
# minimal Debian boot: systemd.unit=aion-minimal.target (basic system + console only)
COPY aion-info /usr/local/bin/aion-info
RUN printf '[Unit]\nDescription=KianV AION minimal system (console only)\nRequires=sysinit.target console-getty.service\nAfter=sysinit.target console-getty.service\nAllowIsolate=yes\n' > /etc/systemd/system/aion-minimal.target \
 && ln -sf /etc/systemd/system/aion-minimal.target /etc/systemd/system/default.target
# kernel modules built into the AION kernel (silences systemd's autofs4/unix module lookups)
COPY modules/ /lib/modules/6.12.6/
RUN touch /lib/modules/6.12.6/modules.order && depmod -b / 6.12.6 \
 && printf '# unix sockets are always built into the AION kernel\ninstall unix /bin/true\n' > /etc/modprobe.d/aion-builtin.conf
# console banner in root's login profile
COPY profile-aion.sh /tmp/profile-aion.sh
RUN cat /tmp/profile-aion.sh >> /root/.profile && rm /tmp/profile-aion.sh
