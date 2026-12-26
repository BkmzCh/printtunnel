#!/bin/bash
set -e

DEBUG_CAPTURE=${DEBUG_CAPTURE:-false}
PORT=${CUPS_EXTERNAL_PORT:-633}
DOMAIN=${DOMAIN_NAME:-localhost}

# CUPS Environment Setup
mkdir -p /run/cups/certs
chmod 755 /run/cups

echo "🔧 Configuring CUPS server..."
cat << EOC > /etc/cups/cupsd.conf
LogLevel warn
MaxLogSize 0
#ColorDeviceByRequest Inside
HostNameLookups Off
KeepAlive On

Port $PORT
Listen /run/cups/cups.sock

ServerAlias *
ServerName $DOMAIN
WebInterface Yes

Browsing Off
BrowseLocalProtocols dnssd

DefaultAuthType None
DefaultEncryption Never

<Location />
  AuthType None
  Encryption Never
  Order allow,deny
  Allow All
</Location>

<Location /admin>
  AuthType None
  Order allow,deny
  Allow All
</Location>

<Policy default>
  <Limit Create-Job Print-Job Print-URI Validate-Job>
    AuthType None
    Order allow,deny
    Allow all
  </Limit>
  <Limit All>
  	AuthType None
    Order deny,allow
    Allow all
  </Limit>
</Policy>
EOC

echo "🚌 Starting D-Bus and Avahi..."
mkdir -p /var/run/dbus
rm -rf /var/run/dbus/*
dbus-daemon --system --fork

if [ -f /etc/avahi/avahi-daemon.conf ]; then
    sed -i 's/.*allow-interfaces=.*/allow-interfaces=eth0,tun0/' /etc/avahi/avahi-daemon.conf
    sed -i 's/.*enable-reflector=.*/enable-reflector=yes/' /etc/avahi/avahi-daemon.conf
    sed -i 's/.*enable-dbus=.*/enable-dbus=yes/' /etc/avahi/avahi-daemon.conf
fi

rm -rf /var/run/avahi-daemon/*.pid
mkdir -p /var/run/avahi-daemon && chown avahi:avahi /var/run/avahi-daemon
avahi-daemon -D

echo "⏳ Waiting for VPN (tun0)..."
CONNECTED=false
for i in {1..15}; do
    TUN_IP=$(ip -f inet addr show tun0 2>/dev/null | grep 'inet ' | awk '{print $2}' | cut -d'/' -f1)
    if [ -n "$TUN_IP" ]; then
        echo "✅ VPN is UP! Internal IP: $TUN_IP"
        CONNECTED=true
        break
    fi
    sleep 2
done

if [ "$CONNECTED" != true ]; then
    echo "❌ ERROR: tun0 not found. Check OpenVPN logs."
    exit 1
fi

usermod -aG lpadmin root

echo "🚀 Starting CUPS daemon..."
/usr/sbin/cupsd -f &
sleep 2

export CUPS_SERVER=/run/cups/cups.sock

echo "📡 Начинаем умное обновление принтеров (сохраняем существующие, добавляем новые)..."

# Получаем список уже существующих в CUPS принтеров
EXISTING_PRINTERS=$(lpstat -p | awk '{print $2}' || true)

echo "🔎 Поиск IPP принтеров (mDNS)..."
for i in {1..6}; do
    RAW_SCAN=$(avahi-browse -rt _ipp._tcp -t 2>/dev/null)
    if echo "$RAW_SCAN" | grep -q "address ="; then
        # Исправлено: ушли от пайпа (| while) к безопасному чтению stream
        while read -r line; do
            if echo "$line" | grep -q "address ="; then
                IP=$(echo "$line" | grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}')
                MODEL=$(echo "$RAW_SCAN" | grep -B 5 "address = \[$IP\]" | grep "^=" | head -n1 | sed 's/.*IPv4 //; s/ Internet Printer.*//; s/ local.*//; s/ \[.*\]//')
                [ -z "$MODEL" ] && MODEL=$(echo "$RAW_SCAN" | grep -B 3 "address = \[$IP\]" | grep "hostname =" | awk -F'[' '{print $2}' | cut -d'.' -f1)
                CLEAN_NAME=$(echo "$MODEL" | sed 's/[^a-zA-Z0-9]/_/g; s/__*/_/g; s/^_//; s/_$//')
                
                if [ -n "$IP" ] && [ -n "$CLEAN_NAME" ]; then
                    if [ -n "$EXISTING_PRINTERS" ] && echo "$EXISTING_PRINTERS" | grep -q "^${CLEAN_NAME}$"; then
                        echo "⏭️ Пропуск IPP: $CLEAN_NAME уже настроен вручную."
                    else
                        echo "➕ Добавление нового IPP: $CLEAN_NAME (ipp://$IP/ipp/print)"
                        lpadmin -p "$CLEAN_NAME" -v "ipp://$IP/ipp/print" -E -m everywhere || echo "⚠️ Ошибка добавления $IP"
                    fi
                fi
            fi
        done < <(echo "$RAW_SCAN" | grep "=" -A 5)
        break
    else
        echo "⏳ Принтеры mDNS пока не найдены ($i/6)..."
        sleep 2
    fi
done

echo "🔌 Сканирование USB устройств..."
USB_DEVICES=$(lpinfo -v 2>/dev/null | grep "usb://" || true)
if [ -n "$USB_DEVICES" ]; then
    while read -r line; do
        [ -z "$line" ] && continue
        USB_URI=$(echo "$line" | awk '{print $2}')
        USB_MODEL=$(echo "$USB_URI" | sed 's/usb:\/\///; s/\?.*//; s/\//_/g')
        SAFE_USB_NAME="USB_${USB_MODEL}"
        
        if [ -n "$EXISTING_PRINTERS" ] && echo "$EXISTING_PRINTERS" | grep -q "^${SAFE_USB_NAME}$"; then
            echo "⏭️ Пропуск USB: $SAFE_USB_NAME уже существует."
        else
            echo "✨ Добавление USB: $SAFE_USB_NAME"
            lpadmin -p "$SAFE_USB_NAME" -v "$USB_URI" -E -m raw
        fi
    done < <(echo "$USB_DEVICES")
fi

echo "📡 Сканирование локальной сети (Port 9100)..."
GATEWAY_IP=$(traceroute -n -m 2 8.8.8.8 | awk 'NR==3 {print $2}')
if [[ $GATEWAY_IP =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    LOCAL_NET=$(echo "$GATEWAY_IP" | cut -d'.' -f1-3).0/24
else
    LOCAL_NET=$(ip -4 addr show eth0 | grep -oP '(?<=inet\s)\d+(\.\d+){3}/\d+' | head -n1)
fi

if [ -n "$LOCAL_NET" ]; then
    EXCLUDED_IPS=$(lpstat -v | grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}' | sort -u)
    FOUND_IPS=$(nmap -n -p 9100 --open "$LOCAL_NET" -oG - | grep "/open/" | awk '{print $2}' | sort -u)

    for L_IP in $FOUND_IPS; do
        if echo "$EXCLUDED_IPS" | grep -q "$L_IP"; then continue; fi
        
        RAW_ZPL=$(echo "~HI" | nc -w 1 "$L_IP" 9100 | tr -dc '[:alnum:],._-' | xargs)
        if [ -n "$RAW_ZPL" ] && [[ "$RAW_ZPL" == *","* ]]; then
            Z_MODEL=$(echo "$RAW_ZPL" | cut -d',' -f2)
            L_NAME="Zebra_${Z_MODEL}"
        else
            SNMP_VAL=$(snmpget -v1 -c public "$L_IP" .1.3.6.1.2.1.1.5.0 -t 1 2>/dev/null | awk -F': ' '{print $2}' | tr -d '"')
            [ -n "$SNMP_VAL" ] && L_NAME="Legacy_${SNMP_VAL}" || L_NAME="Printer_9100_${L_IP//./_}"
        fi
        SAFE_NAME=$(echo "$L_NAME" | sed 's/[^a-zA-Z0-9]/_/g; s/__*/_/g; s/^_//; s/_$//')
        
        if [ -n "$EXISTING_PRINTERS" ] && echo "$EXISTING_PRINTERS" | grep -q "^${SAFE_NAME}$"; then
            echo "⏭️ Пропуск Legacy/Zebra: $SAFE_NAME уже есть в системе."
        else
            echo "✨ Добавление нового Legacy/Zebra: $SAFE_NAME"
            lpadmin -p "$SAFE_NAME" -v "socket://$L_IP:9100" -E -m raw
        fi
    done
fi

echo "✅ Синхронизация завершена. PrintTunnel готов к работе!"

	if [ "$DEBUG_CAPTURE" == "true" ]; then
    	echo "🔍 РЕЖИМ ОТЛАДКИ: Перехват данных ZPL в /tmp/debug.zpl"
    	# Слушаем порт 9100 и пишем всё, что туда прилетает
    	socat TCP-LISTEN:9100,fork,reuseaddr SYSTEM:'tee -a /tmp/debug.zpl' &
	fi


while true; do
    for i in {1..3}; do
        pgrep cupsd > /dev/null && pgrep avahi-daemon > /dev/null && STATUS=0 || STATUS=1
        if [ $STATUS -eq 0 ]; then break; fi
        sleep 1
    done

    if [ $STATUS -ne 0 ]; then
        echo "❌ Critical service died. Exiting..."
        exit 1
    fi

    sleep 10

done
