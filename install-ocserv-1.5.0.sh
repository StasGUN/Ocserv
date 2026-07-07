#!/usr/bin/env bash
#===============================================================================
#  https://github.com/StasGUN/Ocserv/
#
#  Сборка и установка OpenConnect VPN Server (ocserv) 1.5.0 из исходников
#  для Ubuntu 24.04/26 и Debian 12/13.
#
#  Скрипт выполняет:
#    1. Обновление операционной системы
#    2. Установку доменного имени хоста
#    3. Установку UFW и открытие портов TCP 22, 80, 443 (+ UDP 443 для DTLS)
#    4. Сборку и установку ocserv 1.5.0 со всеми зависимостями,
#       копию конфигурации по умолчанию в ocserv.conf.back
#    5. Настройку ocserv.conf: DNS 8.8.8.8 / 1.1.1.1, адресное пространство
#       запрашивается у пользователя (например 192.168.111.0 255.255.255.0)
#    6. Настройку NAT (MASQUERADE) для всех пользователей VPN
#    7. Создание пользователя и пароля для подключения
#
#  Запуск:  sudo bash install-ocserv-1.5.0.sh
#  Лог:     /var/log/ocserv-install-<дата>.log
#===============================================================================

set -Eeuo pipefail

#----------------------------- Константы --------------------------------------
OCSERV_VERSION="1.5.0"
OCSERV_URL="https://www.infradead.org/ocserv/download/ocserv-${OCSERV_VERSION}.tar.xz"
SRC_DIR="/usr/local/src"
CONF_DIR="/etc/ocserv"
CONF_FILE="${CONF_DIR}/ocserv.conf"
PASSWD_FILE="${CONF_DIR}/ocpasswd"
CERT_DIR="${CONF_DIR}/ssl"
LOG_FILE="/var/log/ocserv-install-$(date +%Y%m%d-%H%M%S).log"

# Цвета вывода
RED='\033[0;31m';  GREEN='\033[0;32m';  YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m';   NC='\033[0m'

#----------------------------- Служебные функции ------------------------------
step()  { echo -e "\n${BLUE}==================================================================${NC}"
          echo -e "${BLUE}  ШАГ $1: $2${NC}"
          echo -e "${BLUE}==================================================================${NC}"; }
info()  { echo -e "${CYAN}  [ИНФО]${NC} $*"; }
ok()    { echo -e "${GREEN}  [ OK ]${NC} $*"; }
warn()  { echo -e "${YELLOW}  [ВНИМ]${NC} $*"; }
fail()  { echo -e "${RED}  [СБОЙ]${NC} $*"; }

# Глобальный перехват необработанных ошибок
on_error() {
    local rc=$1 line=$2 cmd=$3
    echo
    fail "Скрипт аварийно завершён!"
    fail "  Код возврата : ${rc}"
    fail "  Строка       : ${line}"
    fail "  Команда      : ${cmd}"
    if [[ -s "$LOG_FILE" ]]; then
        echo -e "${RED}  Последние 30 строк лога (${LOG_FILE}):${NC}"
        tail -n 30 "$LOG_FILE" | sed 's/^/      /'
    fi
    echo -e "${YELLOW}  Полный лог установки: ${LOG_FILE}${NC}"
    exit "$rc"
}
trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

# run "описание" команда [аргументы...]
# Показывает прогресс, пишет вывод в лог, при ошибке печатает подробности.
run() {
    local desc="$1"; shift
    printf "  %-58s" "-> ${desc} ..."
    echo -e "\n\$ $*" >>"$LOG_FILE"
    if "$@" >>"$LOG_FILE" 2>&1; then
        echo -e "${GREEN}[ОК]${NC}"
    else
        local rc=$?
        echo -e "${RED}[ОШИБКА, код ${rc}]${NC}"
        fail "Команда завершилась с ошибкой: $*"
        echo -e "${RED}  Последние 30 строк вывода команды:${NC}"
        tail -n 30 "$LOG_FILE" | sed 's/^/      /'
        echo -e "${YELLOW}  Полный лог: ${LOG_FILE}${NC}"
        exit "$rc"
    fi
}

# Проверка корректности IPv4-адреса
valid_ip() {
    local ip=$1 o
    [[ $ip =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    IFS='.' read -r -a o <<<"$ip"
    for i in "${o[@]}"; do (( i <= 255 )) || return 1; done
    return 0
}

# Преобразование маски (255.255.255.0) в CIDR (24)
mask2cidr() {
    local mask=$1 bits=0 octet
    IFS='.' read -r -a octet <<<"$mask"
    for o in "${octet[@]}"; do
        case $o in
            255) ((bits+=8));; 254) ((bits+=7));; 252) ((bits+=6));;
            248) ((bits+=5));; 240) ((bits+=4));; 224) ((bits+=3));;
            192) ((bits+=2));; 128) ((bits+=1));; 0) ;;
            *) return 1;;
        esac
    done
    echo "$bits"
}

#----------------------------- Предварительные проверки -----------------------
clear || true
echo -e "${GREEN}"
echo "  ==============================================================="
echo "   Установщик OpenConnect VPN Server (ocserv) ${OCSERV_VERSION}"
echo "   для Ubuntu / Debian"
echo "  ==============================================================="
echo -e "${NC}"

touch "$LOG_FILE"
info "Лог установки: ${LOG_FILE}"

if [[ $EUID -ne 0 ]]; then
    fail "Скрипт должен быть запущен от root. Используйте: sudo bash $0"
    exit 1
fi

if [[ ! -f /etc/debian_version ]]; then
    fail "Поддерживаются только Ubuntu и Debian (не найден /etc/debian_version)."
    exit 1
fi
ok "Обнаружена система: $(. /etc/os-release && echo "$PRETTY_NAME")"

EXT_IF=$(ip -4 route show default | awk '{print $5; exit}')
EXT_IP=$(ip -4 addr show "$EXT_IF" 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | head -n1)
if [[ -z "${EXT_IF}" ]]; then
    fail "Не удалось определить внешний сетевой интерфейс (маршрут по умолчанию)."
    exit 1
fi
ok "Внешний интерфейс: ${EXT_IF} (IP: ${EXT_IP:-неизвестен})"

#----------------------------- Опрос пользователя ------------------------------
echo
echo -e "${YELLOW}--- Ввод параметров установки -------------------------------------${NC}"

# Доменное имя хоста
while true; do
    read -rp "  Введите доменное имя сервера (FQDN, например vpn.example.com): " HOST_FQDN
    if [[ "$HOST_FQDN" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ && "$HOST_FQDN" == *.* ]]; then
        break
    fi
    warn "Некорректное доменное имя, попробуйте ещё раз."
done

# Адресное пространство VPN
while true; do
    read -rp "  Введите адресное пространство VPN (например: 192.168.111.0 255.255.255.0): " VPN_NET VPN_MASK
    if ! valid_ip "${VPN_NET:-}"; then warn "Некорректный адрес сети: '${VPN_NET:-пусто}'"; continue; fi
    if ! valid_ip "${VPN_MASK:-}"; then warn "Некорректная маска: '${VPN_MASK:-пусто}'"; continue; fi
    if ! VPN_CIDR=$(mask2cidr "$VPN_MASK"); then warn "Маска '$VPN_MASK' не является корректной сетевой маской."; continue; fi
    break
done
ok "Сеть VPN: ${VPN_NET}/${VPN_CIDR} (маска ${VPN_MASK})"

# Пользователь VPN
while true; do
    read -rp "  Введите имя пользователя VPN: " VPN_USER
    [[ "$VPN_USER" =~ ^[a-zA-Z0-9_.-]+$ ]] && break
    warn "Имя может содержать только буквы, цифры, '_', '.', '-'."
done
while true; do
    read -rsp "  Введите пароль пользователя ${VPN_USER}: " VPN_PASS; echo
    read -rsp "  Повторите пароль: " VPN_PASS2; echo
    [[ -n "$VPN_PASS" && "$VPN_PASS" == "$VPN_PASS2" ]] && break
    warn "Пароли не совпадают или пусты. Повторите ввод."
done

# Тип сертификата
echo "  Выберите тип TLS-сертификата:"
echo "    1) Let's Encrypt (требуется, чтобы ${HOST_FQDN} указывал на этот сервер)"
echo "    2) Самоподписанный (клиент покажет предупреждение о доверии)"
read -rp "  Ваш выбор [1/2] (по умолчанию 2): " CERT_CHOICE
CERT_CHOICE=${CERT_CHOICE:-2}
LE_EMAIL=""
if [[ "$CERT_CHOICE" == "1" ]]; then
    read -rp "  E-mail для Let's Encrypt (Enter — без e-mail): " LE_EMAIL
fi

#=========================== ШАГ 1: Обновление ОС ==============================
step 1 "Обновление операционной системы"
export DEBIAN_FRONTEND=noninteractive
run "Обновление списка пакетов (apt-get update)"  apt-get update -y
run "Обновление установленных пакетов (upgrade)"  apt-get -o Dpkg::Options::="--force-confold" upgrade -y
ok "Система обновлена."

#=========================== ШАГ 2: Имя хоста ==================================
step 2 "Установка доменного имени хоста"
run "Установка hostname '${HOST_FQDN}'" hostnamectl set-hostname "$HOST_FQDN"
SHORT_HOST="${HOST_FQDN%%.*}"
if grep -qE "^127\.0\.1\.1" /etc/hosts; then
    run "Обновление записи в /etc/hosts" sed -i "s/^127\.0\.1\.1.*/127.0.1.1 ${HOST_FQDN} ${SHORT_HOST}/" /etc/hosts
else
    echo "127.0.1.1 ${HOST_FQDN} ${SHORT_HOST}" >> /etc/hosts
    ok "Добавлена запись в /etc/hosts"
fi
ok "Имя хоста установлено: $(hostname -f 2>/dev/null || hostname)"

#=========================== ШАГ 3: UFW и порты ================================
step 3 "Установка UFW и открытие портов TCP 22, 80, 443"
run "Установка пакета ufw"           apt-get install -y ufw
run "Разрешение порта TCP 22 (SSH)"  ufw allow 22/tcp
run "Разрешение порта TCP 80"        ufw allow 80/tcp
run "Разрешение порта TCP 443"       ufw allow 443/tcp
run "Разрешение порта UDP 443 (DTLS для ускорения VPN)" ufw allow 443/udp
run "Включение UFW"                  ufw --force enable
ok "Брандмауэр настроен. Статус:"
ufw status | sed 's/^/      /'

#=========================== ШАГ 4: Сборка ocserv ==============================
step 4 "Установка ocserv ${OCSERV_VERSION} со всеми зависимостями"

info "Установка зависимостей для сборки..."
run "Установка инструментов сборки и библиотек" apt-get install -y \
    build-essential pkg-config meson ninja-build gperf wget xz-utils \
    ca-certificates gnutls-bin libgnutls28-dev libev-dev libreadline-dev \
    libseccomp-dev libpam0g-dev liblz4-dev libnl-route-3-dev libkrb5-dev \
    liboath-dev libprotobuf-c-dev protobuf-c-compiler libwrap0-dev \
    iptables ipcalc

info "Загрузка исходного кода ocserv ${OCSERV_VERSION}..."
mkdir -p "$SRC_DIR"
cd "$SRC_DIR"
run "Скачивание ${OCSERV_URL}" wget -q --show-progress -O "ocserv-${OCSERV_VERSION}.tar.xz" "$OCSERV_URL"
run "Распаковка архива" tar -xf "ocserv-${OCSERV_VERSION}.tar.xz"
cd "ocserv-${OCSERV_VERSION}"

info "Конфигурирование сборки через meson (подробности в логе)..."
run "Конфигурирование (meson setup build)" \
    meson setup build --prefix=/usr --sysconfdir=/etc --buildtype=release
info "Компиляция (может занять несколько минут)..."
run "Компиляция (ninja -C build)" ninja -C build
run "Установка (ninja -C build install)" ninja -C build install
run "Обновление кэша библиотек (ldconfig)" ldconfig

# Проверка результата установки
if ! command -v ocserv >/dev/null 2>&1; then
    fail "Бинарный файл ocserv не найден после установки. См. лог: ${LOG_FILE}"
    exit 1
fi
ok "Установлен: $(ocserv --version 2>&1 | head -n1)"

info "Копирование конфигурации по умолчанию..."
mkdir -p "$CONF_DIR" "$CERT_DIR"
SAMPLE_CFG=$(find . -maxdepth 3 -name "sample.config" -o -maxdepth 3 -name "ocserv.conf" 2>/dev/null | head -n1)
if [[ -n "$SAMPLE_CFG" ]]; then
    run "Копия ${SAMPLE_CFG#./} -> ${CONF_DIR}/ocserv.conf.back" \
        cp "$SAMPLE_CFG" "${CONF_DIR}/ocserv.conf.back"
    ok "Резервная копия конфигурации по умолчанию: ${CONF_DIR}/ocserv.conf.back"
else
    warn "Файл конфигурации по умолчанию не найден в исходниках — ocserv.conf.back не создан."
fi

# Системный пользователь для ocserv
if ! id -u ocserv >/dev/null 2>&1; then
    run "Создание системного пользователя 'ocserv'" \
        useradd -r -M -d /var/lib/ocserv -s /usr/sbin/nologin ocserv
fi

#--------------------------- TLS-сертификаты ----------------------------------
info "Получение TLS-сертификата..."
SERVER_CERT="${CERT_DIR}/server-cert.pem"
SERVER_KEY="${CERT_DIR}/server-key.pem"

if [[ "$CERT_CHOICE" == "1" ]]; then
    run "Установка certbot" apt-get install -y certbot
    CB_ARGS=(certonly --standalone --non-interactive --agree-tos -d "$HOST_FQDN")
    if [[ -n "$LE_EMAIL" ]]; then CB_ARGS+=(-m "$LE_EMAIL"); else CB_ARGS+=(--register-unsafely-without-email); fi
    if certbot "${CB_ARGS[@]}" >>"$LOG_FILE" 2>&1; then
        SERVER_CERT="/etc/letsencrypt/live/${HOST_FQDN}/fullchain.pem"
        SERVER_KEY="/etc/letsencrypt/live/${HOST_FQDN}/privkey.pem"
        ok "Получен сертификат Let's Encrypt для ${HOST_FQDN}"
        # Автоперезапуск ocserv при обновлении сертификата
        mkdir -p /etc/letsencrypt/renewal-hooks/deploy
        cat > /etc/letsencrypt/renewal-hooks/deploy/restart-ocserv.sh <<'HOOK'
#!/bin/sh
systemctl restart ocserv
HOOK
        chmod +x /etc/letsencrypt/renewal-hooks/deploy/restart-ocserv.sh
    else
        warn "Не удалось получить сертификат Let's Encrypt (проверьте DNS-запись ${HOST_FQDN})."
        warn "Подробности в логе: ${LOG_FILE}. Будет создан самоподписанный сертификат."
        CERT_CHOICE=2
    fi
fi

if [[ "$CERT_CHOICE" != "1" ]]; then
    cat > "${CERT_DIR}/server.tmpl" <<EOF
cn = "${HOST_FQDN}"
organization = "OpenConnect VPN"
expiration_days = 3650
signing_key
encryption_key
tls_www_server
EOF
    run "Генерация приватного ключа" \
        certtool --generate-privkey --outfile "$SERVER_KEY"
    run "Генерация самоподписанного сертификата" \
        certtool --generate-self-signed --load-privkey "$SERVER_KEY" \
                 --template "${CERT_DIR}/server.tmpl" --outfile "$SERVER_CERT"
    chmod 600 "$SERVER_KEY"
    ok "Создан самоподписанный сертификат (10 лет): ${SERVER_CERT}"
fi

#=========================== ШАГ 5: Конфигурация ocserv ========================
step 5 "Настройка ${CONF_FILE} (DNS 8.8.8.8 / 1.1.1.1, сеть ${VPN_NET}/${VPN_CIDR})"

cat > "$CONF_FILE" <<EOF
# =============================================================
#  ocserv.conf — создан скриптом установки $(date '+%Y-%m-%d %H:%M')
#  Конфигурация по умолчанию сохранена в: ${CONF_DIR}/ocserv.conf.back
# =============================================================

# Аутентификация по локальному файлу паролей
auth = "plain[passwd=${PASSWD_FILE}]"

# Порты
tcp-port = 443
udp-port = 443

# Запуск воркеров от непривилегированного пользователя
run-as-user = ocserv
run-as-group = ocserv

socket-file = /run/ocserv/ocserv.sock
pid-file = /run/ocserv/ocserv.pid
use-occtl = true
isolate-workers = true

# TLS-сертификаты
server-cert = ${SERVER_CERT}
server-key = ${SERVER_KEY}

# Ограничения и таймауты
max-clients = 128
max-same-clients = 2
rate-limit-ms = 100
server-stats-reset-time = 604800
keepalive = 32400
dpd = 90
mobile-dpd = 1800
switch-to-tcp-timeout = 25
try-mtu-discovery = true
auth-timeout = 240
min-reauth-time = 300
max-ban-score = 80
ban-reset-time = 1200
cookie-timeout = 300
deny-roaming = false
rekey-time = 172800
rekey-method = ssl

tls-priorities = "NORMAL:%SERVER_PRECEDENCE:%COMPAT:-VERS-SSL3.0:-VERS-TLS1.0:-VERS-TLS1.1"

# Совместимость с клиентами Cisco AnyConnect
cisco-client-compat = true
dtls-legacy = true
client-bypass-protocol = false

# Сетевые параметры
device = vpns
predictable-ips = true
default-domain = ${HOST_FQDN}

# Адресное пространство VPN (задано при установке)
ipv4-network = ${VPN_NET}
ipv4-netmask = ${VPN_MASK}

# DNS-серверы, выдаваемые клиентам
dns = 8.8.8.8
dns = 1.1.1.1

# Маршруты не заданы -> весь трафик клиента идёт через VPN
ping-leases = false
EOF
ok "Файл конфигурации создан: ${CONF_FILE}"

info "Создание systemd-юнита ocserv.service..."
cat > /etc/systemd/system/ocserv.service <<EOF
[Unit]
Description=OpenConnect SSL VPN server ${OCSERV_VERSION}
Documentation=man:ocserv(8)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/sbin/ocserv --foreground --config ${CONF_FILE}
ExecReload=/bin/kill -HUP \$MAINPID
RuntimeDirectory=ocserv
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
run "Перечитывание конфигурации systemd" systemctl daemon-reload
ok "Юнит /etc/systemd/system/ocserv.service создан."

#=========================== ШАГ 6: NAT ========================================
step 6 "Настройка NAT для всех пользователей VPN"

# 1) Включение форвардинга пакетов
cat > /etc/sysctl.d/99-ocserv-forward.conf <<EOF
net.ipv4.ip_forward = 1
EOF
run "Включение net.ipv4.ip_forward" sysctl -p /etc/sysctl.d/99-ocserv-forward.conf

# 2) Политика форвардинга UFW -> ACCEPT
run "Установка DEFAULT_FORWARD_POLICY=ACCEPT" \
    sed -i 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="ACCEPT"/' /etc/default/ufw

# 3) Правило MASQUERADE в /etc/ufw/before.rules
if ! grep -q "OCSERV NAT" /etc/ufw/before.rules; then
    cp /etc/ufw/before.rules /etc/ufw/before.rules.back
    TMP_RULES=$(mktemp)
    cat > "$TMP_RULES" <<EOF
# OCSERV NAT — добавлено установщиком ocserv $(date '+%Y-%m-%d')
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s ${VPN_NET}/${VPN_CIDR} -o ${EXT_IF} -j MASQUERADE
COMMIT
# OCSERV NAT END

EOF
    cat /etc/ufw/before.rules >> "$TMP_RULES"
    mv "$TMP_RULES" /etc/ufw/before.rules
    ok "Правило MASQUERADE добавлено в /etc/ufw/before.rules (копия: before.rules.back)"
else
    warn "Правило NAT уже присутствует в /etc/ufw/before.rules — пропускаю."
fi

# 4) Разрешение форвардинга трафика из сети VPN
run "Разрешение маршрутизации из ${VPN_NET}/${VPN_CIDR}" \
    ufw route allow from "${VPN_NET}/${VPN_CIDR}"
run "Перезагрузка UFW" ufw reload
ok "NAT настроен: ${VPN_NET}/${VPN_CIDR} -> ${EXT_IF} (MASQUERADE)"

#=========================== ШАГ 7: Пользователь VPN ===========================
step 7 "Создание пользователя VPN и запуск службы"

info "Создание пользователя '${VPN_USER}' в ${PASSWD_FILE}..."
if printf '%s\n%s\n' "$VPN_PASS" "$VPN_PASS" | ocpasswd -c "$PASSWD_FILE" "$VPN_USER" >>"$LOG_FILE" 2>&1; then
    chmod 600 "$PASSWD_FILE"
    ok "Пользователь '${VPN_USER}' создан."
else
    fail "Не удалось создать пользователя. См. лог: ${LOG_FILE}"
    exit 1
fi

run "Включение автозапуска ocserv"  systemctl enable ocserv
run "Запуск службы ocserv"          systemctl restart ocserv
sleep 2

if systemctl is-active --quiet ocserv; then
    ok "Служба ocserv запущена и работает."
else
    fail "Служба ocserv НЕ запустилась!"
    fail "Диагностика:"
    systemctl status ocserv --no-pager | sed 's/^/      /' || true
    journalctl -u ocserv -n 30 --no-pager | sed 's/^/      /' || true
    exit 1
fi

#=========================== Итог ==============================================
echo
echo -e "${GREEN}==================================================================${NC}"
echo -e "${GREEN}  УСТАНОВКА ЗАВЕРШЕНА УСПЕШНО${NC}"
echo -e "${GREEN}==================================================================${NC}"
echo -e "  Сервер          : ${HOST_FQDN} (${EXT_IP:-IP сервера})"
echo -e "  Порт            : 443 (TCP + UDP/DTLS)"
echo -e "  Версия ocserv   : $(ocserv --version 2>&1 | head -n1)"
echo -e "  Сеть VPN        : ${VPN_NET} ${VPN_MASK}"
echo -e "  DNS клиентов    : 8.8.8.8, 1.1.1.1"
echo -e "  NAT             : ${VPN_NET}/${VPN_CIDR} -> ${EXT_IF}"
echo -e "  Пользователь    : ${VPN_USER}"
echo -e "  Конфигурация    : ${CONF_FILE}"
echo -e "  Копия дефолта   : ${CONF_DIR}/ocserv.conf.back"
echo -e "  Лог установки   : ${LOG_FILE}"
echo
echo -e "  Подключение (клиенты): Cisco AnyConnect / Cisco Secure Client /"
echo -e "  OpenConnect — адрес сервера: ${HOST_FQDN}:443"
echo
echo -e "  Полезные команды:"
echo -e "    occtl show users                          — активные подключения"
echo -e "    ocpasswd -c ${PASSWD_FILE} <имя>   — добавить пользователя"
echo -e "    ocpasswd -c ${PASSWD_FILE} -d <имя> — удалить пользователя"
echo -e "    systemctl status ocserv                   — статус службы"
echo -e "    journalctl -u ocserv -f                   — журнал в реальном времени"
echo
exit 0
