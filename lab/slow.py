# a line of a known speed shared by all requests: /piece?mbit=45&kb=6000
import http.server,threading,time,urllib.parse as U
L=threading.Lock();free=[0.0]
class H(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(s,*a):pass
    def do_GET(s):
        q=dict(U.parse_qsl(U.urlparse(s.path).query));r=float(q['mbit'])*125000;n=int(q['kb'])*1000
        time.sleep(.3);s.send_response(200);s.send_header('Content-Length',str(n));s.end_headers()
        while n>0:
            k=min(16000,n);n-=k
            with L:
                t=max(time.time()-.05,free[0])+k/r;free[0]=t
            d=t-time.time()
            if d>.03:time.sleep(d-.01)
            s.wfile.write(b'x'*k)
http.server.ThreadingHTTPServer(('127.0.0.1',8010),H).serve_forever()
