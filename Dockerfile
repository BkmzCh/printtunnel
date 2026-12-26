FROM debian:bookworm-slim

LABEL maintainer="BkmzCh <bkmzch@gmail.com>"
LABEL description="PrintTunnel: CUPS + OpenVPN + Avahi Bridge"

RUN apt-get update && apt-get install -y --no-install-recommends\
    cups cups-filters avahi-daemon avahi-utils \
    colord \
    libusb-1.0-0 \
    libnss-mdns dbus ghostscript \
    traceroute iproute2 procps net-tools grep \
    iputils-ping nmap snmp netcat-openbsd socat \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# Enable mDNS resolution
RUN sed -i 's/hosts:.*/hosts:          files mdns4_minimal [NOTFOUND=return] dns mdns4/' /etc/nsswitch.conf
RUN sed -i 's/^FileDevice No/FileDevice Yes/' /etc/cups/cups-files.conf

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
