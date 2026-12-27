--- addr/route ---
    inet 172.31.240.1/24 brd 172.31.240.255 scope global br-d81469c33f2b
local 172.31.240.1 dev lo src 172.31.240.1 uid 0 
    cache <local> 
0:	from all lookup local
32766:	from all lookup main
32767:	from all lookup default
--- nat/mangle ---
-P PREROUTING ACCEPT
-P INPUT ACCEPT
-P OUTPUT ACCEPT
-P POSTROUTING ACCEPT
-N DOCKER
-A PREROUTING -m addrtype --dst-type LOCAL -j DOCKER
-A OUTPUT ! -d 127.0.0.0/8 -m addrtype --dst-type LOCAL -j DOCKER
-A POSTROUTING -s 172.31.240.0/24 ! -o br-d81469c33f2b -j MASQUERADE
-A POSTROUTING -s 172.17.0.0/16 ! -o docker0 -j MASQUERADE
-A POSTROUTING -s 172.80.0.0/24 ! -o br-d752ea36279a -j MASQUERADE
-A DOCKER -d 192.168.1.3/32 ! -i br-d752ea36279a -p tcp -m tcp --dport 5601 -j DNAT --to-destination 172.80.0.2:5601
-A DOCKER -d 192.168.1.3/32 ! -i br-d752ea36279a -p tcp -m tcp --dport 9200 -j DNAT --to-destination 172.80.0.3:9200
-A DOCKER -d 192.168.1.3/32 ! -i br-d752ea36279a -p tcp -m tcp --dport 9300 -j DNAT --to-destination 172.80.0.3:9300
-A DOCKER -d 127.0.0.1/32 ! -i br-d81469c33f2b -p tcp -m tcp --dport 9093 -j DNAT --to-destination 172.31.240.2:9093
-A DOCKER -d 127.0.0.1/32 ! -i br-d81469c33f2b -p tcp -m tcp --dport 9090 -j DNAT --to-destination 172.31.240.3:9090
-A DOCKER -d 127.0.0.1/32 ! -i br-d81469c33f2b -p tcp -m tcp --dport 9115 -j DNAT --to-destination 172.31.240.4:9115
-A DOCKER -d 127.0.0.1/32 ! -i br-d81469c33f2b -p tcp -m tcp --dport 8060 -j DNAT --to-destination 172.31.240.6:8060
-A DOCKER -d 127.0.0.1/32 ! -i br-d81469c33f2b -p tcp -m tcp --dport 3000 -j DNAT --to-destination 172.31.240.7:3000
-P PREROUTING ACCEPT
-P INPUT ACCEPT
-P FORWARD ACCEPT
-P OUTPUT ACCEPT
-P POSTROUTING ACCEPT
156:		ip saddr 172.31.240.0/24 tcp dport 9443 counter packets 2 bytes 120 accept
184:		ip daddr 172.31.240.7 iifname != "br-d81469c33f2b" oifname "br-d81469c33f2b" tcp dport 3000 counter packets 0 bytes 0 accept
185:		ip daddr 172.31.240.6 iifname != "br-d81469c33f2b" oifname "br-d81469c33f2b" tcp dport 8060 counter packets 0 bytes 0 accept
186:		ip daddr 172.31.240.4 iifname != "br-d81469c33f2b" oifname "br-d81469c33f2b" tcp dport 9115 counter packets 0 bytes 0 accept
187:		ip daddr 172.31.240.3 iifname != "br-d81469c33f2b" oifname "br-d81469c33f2b" tcp dport 9090 counter packets 0 bytes 0 accept
188:		ip daddr 172.31.240.2 iifname != "br-d81469c33f2b" oifname "br-d81469c33f2b" tcp dport 9093 counter packets 0 bytes 0 accept
469:		ip daddr 192.168.1.3 iifname != "br-d752ea36279a" tcp dport 5601 counter packets 369 bytes 22140 dnat to 172.80.0.2:5601
470:		ip daddr 192.168.1.3 iifname != "br-d752ea36279a" tcp dport 9200 counter packets 10 bytes 600 dnat to 172.80.0.3:9200
471:		ip daddr 192.168.1.3 iifname != "br-d752ea36279a" tcp dport 9300 counter packets 0 bytes 0 dnat to 172.80.0.3:9300
472:		ip daddr 127.0.0.1 iifname != "br-d81469c33f2b" tcp dport 9093 counter packets 0 bytes 0 dnat to 172.31.240.2:9093
473:		ip daddr 127.0.0.1 iifname != "br-d81469c33f2b" tcp dport 9090 counter packets 0 bytes 0 dnat to 172.31.240.3:9090
474:		ip daddr 127.0.0.1 iifname != "br-d81469c33f2b" tcp dport 9115 counter packets 0 bytes 0 dnat to 172.31.240.4:9115
475:		ip daddr 127.0.0.1 iifname != "br-d81469c33f2b" tcp dport 8060 counter packets 0 bytes 0 dnat to 172.31.240.6:8060
476:		ip daddr 127.0.0.1 iifname != "br-d81469c33f2b" tcp dport 3000 counter packets 0 bytes 0 dnat to 172.31.240.7:3000
491:		ip saddr 172.31.240.0/24 oifname != "br-d81469c33f2b" counter packets 14095 bytes 845700 masquerade
492:		ip saddr 172.17.0.0/16 oifname != "docker0" counter packets 0 bytes 0 masquerade
493:		ip saddr 172.80.0.0/24 oifname != "br-d752ea36279a" counter packets 0 bytes 0 masquerade
515:		ip daddr 172.31.240.2 iifname != "br-d81469c33f2b" counter packets 0 bytes 0 drop
517:		ip daddr 172.31.240.3 iifname != "br-d81469c33f2b" counter packets 0 bytes 0 drop
519:		ip daddr 172.31.240.4 iifname != "br-d81469c33f2b" counter packets 0 bytes 0 drop
521:		ip daddr 172.31.240.5 iifname != "br-d81469c33f2b" counter packets 0 bytes 0 drop
522:		ip daddr 172.31.240.6 iifname != "br-d81469c33f2b" counter packets 0 bytes 0 drop
524:		ip daddr 172.31.240.7 iifname != "br-d81469c33f2b" counter packets 0 bytes 0 drop
--- proxy proc/port ---
tcp   LISTEN 0      511            172.31.240.1:9443       0.0.0.0:*    users:(("nginx",pid=120499,fd=10),("nginx",pid=120498,fd=10),("nginx",pid=120497,fd=10),("nginx",pid=120496,fd=10),("nginx",pid=28559,fd=10))
--- nginx real_ip ---
