middleware (0/1 up)
Endpoint	State	Labels	Last Scrape	Scrape Duration	Error
https://192.168.1.1:9443/metrics/mw/nacos	DOWN	
component="nacos"env="prod"host="server2"instance="192.168.1.1:9443"job="middleware"name="nacos"
850.000ms ago	
1.322ms
server returned HTTP status 502 Bad Gateway
middleware-health (1/1 up)
Endpoint	State	Labels	Last Scrape	Scrape Duration	Error
http://blackbox:9115/probe
module="http_2xx_mtls"target="https://192.168.1.1:9443/health/mw/nacos"	UP	
component="nacos"env="prod"host="server2"instance="https://192.168.1.1:9443/health/mw/nacos"job="middleware-health"name="nacos"
9.638s ago	
17.765ms


9443的openresty，nacos 我估计写错端口，openresty也显示 无法调用 接口
prometheus 页面显示1个失败，1个成功？

---
java 的 jvm 以前测试过正常
jvm (2/2 up)
Endpoint	State	Labels	Last Scrape	Scrape Duration	Error
https://192.168.1.2:9443/metrics/jvm/gateway	UP	
app="gateway"env="prod"host="server1"instance="192.168.1.2:9443"job="jvm"
7.518s ago	
62.169ms
https://192.168.1.2:9443/metrics/jvm/auth	UP	
app="auth"env="prod"host="server1"instance="192.168.1.2:9443"job="jvm"
11.320s ago	
53.344ms
jvm-health (2/2 up)
Endpoint	State	Labels	Last Scrape	Scrape Duration	Error
http://blackbox:9115/probe
module="http_2xx_mtls"target="https://192.168.1.2:9443/health/jvm/gateway"	UP	
app="gateway"env="prod"host="server1"instance="https://192.168.1.2:9443/health/jvm/gateway"job="jvm-health"
11.258s ago	
21.384ms
http://blackbox:9115/probe
module="http_2xx_mtls"target="https://192.168.1.2:9443/health/jvm/auth"	UP	
app="auth"env="prod"host="server1"instance="https://192.168.1.2:9443/health/jvm/auth"job="jvm-health"
10.249s ago	
20.194ms
