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
wget  https://github.com/StasGUN/Ocserv/blob/main/install-ocserv-1.5.0.sh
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
