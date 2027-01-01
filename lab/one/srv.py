import http.server,re,time,os,sys
D=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','st')
L=open(D+'/all.m3u8').read(); L=re.sub(r'#EXT-X-START.*\n','',L)
# the list as the server makes it: every copy has a folder of its own
parts=L.split('#EXT-X-DISCONTINUITY\n'); L='#EXT-X-DISCONTINUITY\n'.join(re.sub(r'(?m)^(#EXT-X-MAP:URI=")?\d/',lambda m:(m.group(1) or '')+'%d/'%k,p) for k,p in enumerate(parts))
one=sum(float(x) for x in re.findall(r'#EXTINF:([\d.]+)',parts[0]))
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        p,_,q=self.path.partition('?'); t='video/mp4'; code=200
        G=D+'/../long/'
        if 'film=long' in q: b=open(G+'all.m3u8','rb').read(); t='application/vnd.apple.mpegurl'
        elif '/LONG/' in p and not p.endswith('/set'):
            f=G+p.rsplit('/',1)[1]
            if os.path.exists(f) and '/0/' in p: b=open(f,'rb').read()
            else: code=404; b=b''
        elif p.endswith('index.m3u8'):
            at=float(re.search(r'start=([\d.]+)',q).group(1))+(one if 'two=1' in q else 0); b=L.replace('#EXTM3U\n','#EXTM3U\n#EXT-X-START:TIME-OFFSET=%.2f,PRECISE=YES\n'%at if at>1 else '#EXTM3U\n',1).encode(); t='application/vnd.apple.mpegurl'
        elif p.endswith('/set'): time.sleep(0.8); b=b'{"ok":true}'; t='application/json'
        else:
            m=re.search(r'/(\d)/(s\d+\.m4s|init\.mp4)$',p)
            f=D+'/%d/%s'%(int(m.group(1))%2,m.group(2)) if m else ''
            if m and os.path.exists(f): time.sleep(0.15); b=open(f,'rb').read()
            else: code=404; b=b''
        print('SRV %.1f %s %s %d'%(time.time()%1000,code,self.path[-60:],len(b)),flush=True)
        self.send_response(code); self.send_header('Content-Type',t); self.send_header('Content-Length',str(len(b))); self.end_headers()
        try: self.wfile.write(b)
        except Exception: pass
http.server.ThreadingHTTPServer(('127.0.0.1',8009),H).serve_forever()
