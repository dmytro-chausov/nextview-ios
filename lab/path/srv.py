# The home server as it is: a line of 31 Mbit/s that starts slowly after a rest, big sizes made only a little faster than the film runs.
import sys,http.server,re,time,os,threading
D=os.path.join(os.path.dirname(os.path.abspath(__file__)),'st'); T0=time.time()
NULL=b'\x47\x1f\xff\x10'+b'\xff'*184; BYTES={'1440':6000000,'480':900000}; RATE={'1440':1.3,'480':5}
line=threading.Lock(); busy=[0.0,0.0] # the line is taken until, going since
def pace(n):
    with line:
        now=time.time()
        if now-busy[0]>0.3: busy[0]=busy[1]=now
        t=busy[0]-busy[1]; k=(3 if t<0.35 else 12 if t<0.7 else 31)*1e6/8
        busy[0]=max(busy[0],now-0.2)+n/k; w=busy[0]-now
    if w>0: time.sleep(w)
NEW=len(sys.argv)>1; lock=threading.Lock(); S={}
def made(q,n):
    with lock:
        now=time.time(); s=S.get(q)
        head=-1 if not s else s[0]+int((now-s[1]-2.5)*RATE[q]/4)-1
        if not s or n<s[0] or n>max(head,s[0])+15:
            s=S[q]=[n,now]; print('SRV %6.1f run %s from %d'%(now-T0,q,n),flush=True)
    return s[1]+2.5+(n-s[0]+1)*4/RATE[q]
done=set(); STG={}; RUN={}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        p,_,qs=self.path.partition('?'); code=200; a=0; typ='video/mp2t'; f=None; more=0
        if '/file/' in p: f=D+('/bars.mkv' if p.endswith('/B') else '/film.mkv'); typ='video/x-matroska'
        elif '/stage/' in p:
            # The film eight times in one list; the 4K picture itself (orig=1) never comes, as on the TV that refuses it.
            m=re.search(r'/stage/T/(\w+)/(.*)$',p); i,w=m.groups(); g=STG.setdefault(i,{0:None}); print('SRV %6.1f stage %s %s %s'%(time.time()-T0,i[:4],w,qs[:90]),flush=True)
            d='1440' if 'burn=' in qs else '480'
            if w=='index.m3u8':
                g[0]='orig' if 'orig=1' in qs else d
                l=open(D+'/1440/index.m3u8').read(); h=l[:l.index('#EXTINF')]; r=l[l.index('#EXTINF'):].replace('#EXT-X-ENDLIST','').strip()+'\n'
                b=(h+'#EXT-X-DISCONTINUITY\n'.join(re.sub(r'(?m)^(s\d+\.ts)$',r'%d/\1'%k,r) for k in range(8))+'#EXT-X-ENDLIST\n').encode(); typ='application/vnd.apple.mpegurl'
            elif w.endswith('/set'): k=int(w.split('/')[0]); g[k]=d; n=int(float(re.search(r'start=([\d.]+)',qs).group(1))//4); RUN[i,k]=[n,time.time()]; time.sleep(5); b=b'{"ok":true}'; typ='application/json'
            else:
                k,n=w.split('/'); d=g[max(x for x in g if x<=int(k))]
                while d=='orig': time.sleep(1)
                k=max(x for x in g if x<=int(k)); n0=int(n[1:6]); u=RUN.get((i,k)) # made at 1.3x from the place that was asked for
                if u:
                    if n0<u[0] or n0>u[0]+15: u[:]=[n0,time.time()]; print('SRV %6.1f stage run again from %d'%(time.time()-T0,n0),flush=True)
                    while time.time()<u[1]+2+(n0-u[0]+1)*4/1.3: time.sleep(0.05)
                b=open(D+'/%s/%s'%(d,n),'rb').read(); print('SRV %6.1f   sent %s'%(time.time()-T0,w),flush=True)
        elif p.endswith('index.m3u8'):
            q=re.search(r'q=h(\d+)',qs).group(1); made(q,int(float(re.search(r'start=([\d.]+)',qs).group(1))//4)); b=open(D+'/%s/index.m3u8'%q).read(); b=re.sub(r'(?m)^(s\d+\.ts)$',r'seg/%s/\1'%q,b).encode(); typ='application/vnd.apple.mpegurl'
        else:
            m=re.search(r'/seg/(\d+)/s(\d+)\.ts$',p); q,n=m.group(1),int(m.group(2))
            if (q,n) not in done:
                t=made(q,n) if n or not NEW or q not in S else time.time()+2.5
                while time.time()<t: time.sleep(0.05)
                done.add((q,n))
            f=D+'/%s/s%05d.ts'%(q,n); b=open(f,'rb').read(); b+=NULL*max(0,(BYTES[q]-len(b))//188); f=None
        if f:
            size=os.path.getsize(f); r=re.match(r'bytes=(\d+)-(\d*)',self.headers.get('Range') or ''); end=size-1
            if r: a=int(r.group(1)); end=min(end,int(r.group(2)) if r.group(2) else end); code=206
            n=end-a+1
        else: n=len(b)
        self.send_response(code); self.send_header('Content-Type',typ); self.send_header('Content-Length',str(n)); self.send_header('Accept-Ranges','bytes')
        if code==206: self.send_header('Content-Range','bytes %d-%d/%d'%(a,a+n-1,size))
        self.end_headers()
        src=open(f,'rb') if f else None
        if src: src.seek(a)
        i=0
        try:
            while i<n:
                c=src.read(min(32768,n-i)) if src else b[i:i+32768]
                pace(len(c)); self.wfile.write(c); i+=len(c)
        except Exception: pass
http.server.ThreadingHTTPServer(('127.0.0.1',8009),H).serve_forever()
