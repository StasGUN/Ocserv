# [РУ] Скрипт установки OCServ 1.5.0 (Openconnect)

Проверено на Ubuntu 24/26, Debian 12/13

Клиент для подключения Cisco Secure Client (AnyConnect) MacOS, iOS, Android, Windows

Скрипт устанавливает: 
<br>&bull; UFW открывая порты - 22 SSH, 80 HTTP, 443 HTTPS. Включает NAT MASQUERADE
<br>&bull; Certbot - автоматическое получение сертификатов Let's Encrypt и продление
<br>&bull; OCServ - скачивет исходники из официального репозитория. Сборка на meson/ninja

<br>Установка в 3 команды:
<br>Скачиваем скрипт:
```
wget  https://github.com/StasGUN/Ocserv/blob/7181e0b7b0982989f670e74915c0580d3544b5f3/install-ocserv-1.5.0.sh
```
<br> Выдаём права:
```
chmod +x install-ocserv-1.5.0.sh
```
<br> Запускаме скрип:
```
bash install-ocserv-1.5.0.sh
```
<br>_______________________________
<br>Создание пользователя:
```
ocpasswd -c /etc/ocserv/ocpasswd имя_пользовтеля
```
<br>Блокировка пользователя:
```
ocpasswd -c /etc/ocserv/ocpasswd -l имя_пользовтеля
```
<br>Разблокировка пользователя:
```
ocpasswd -c /etc/ocserv/ocpasswd -u имя_пользовтеля
```
<br>Удаление пользователя:
```
ocpasswd -c /etc/ocserv/ocpasswd -d имя_пользовтеля
```

# [EN] OCServ 1.5.0 installation script (Openconnect)

Tested on Ubuntu 24/26, Debian 12/13

Client for connecting Cisco Secure Client (AnyConnect) MacOS, iOS, Android, Windows

The script installs:
<br>&bull; UFW opening ports - 22 SSH, 80 HTTP, 443 HTTPS. Includes NAT MASQUERADE
<br>&bull; Certbot - automatically obtain Let's Encrypt certificates and renew them
<br>&bull; OCServ - downloads sources from the official repository. Assembly on meson/ninja

<br>Installation in 3 commands:
<br>Download the script:
```
wget  https://github.com/StasGUN/Ocserv/blob/main/install-ocserv-1.5.0en.sh
```
<br> We issue rights:
```
chmod +x install-ocserv-1.5.0en.sh
```
<br> Startup creaking:
```
bash install-ocserv-1.5.0.sh
```
<br>_______________________________
<br>Creating a user:
```
ocpasswd -c /etc/ocserv/ocpasswd username
```
<br>User blocking:
```
ocpasswd -c /etc/ocserv/ocpasswd -l username
```
<br>Unlocking a user:
```
ocpasswd -c /etc/ocserv/ocpasswd -u username
```
<br>Removing a user:
```
ocpasswd -c /etc/ocserv/ocpasswd -d username
```
