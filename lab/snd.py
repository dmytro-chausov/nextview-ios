import http.server,socketserver,time,os
T=time.time
class H(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(s,*a):pass
    def do_GET(s):
        n=s.path.split('?')[0].lstrip('/');t='application/vnd.apple.mpegurl'
        if n=='m.m3u8':
            d='#EXTM3U\n#EXT-X-VERSION:4\n#EXT-X-INDEPENDENT-SEGMENTS\n'
            for i,(nm,l) in enumerate([('1. Укр','uk'),('2. Рус','ru'),('3. Рус (3)','ru')]):d+='#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="%s",LANGUAGE="%s",CHANNELS="2",URI="a%d.m3u8",DEFAULT=%s,AUTOSELECT=YES\n'%(nm,l,i,'YES' if i==1 else 'NO')
            d=(d+'#EXT-X-STREAM-INF:BANDWIDTH=600000,AVERAGE-BANDWIDTH=500000,RESOLUTION=320x180,CODECS="avc1.64000d,mp4a.40.2",AUDIO="a"\nv.m3u8\n').encode()
        else:
            d=open('lab/snd/'+os.path.basename(n),'rb').read()
            if n.endswith('.ts'):t='video/mp2t'
        print('SRV %.2f %s'%(T(),n),flush=True);time.sleep(.12)
        try:
            s.send_response(200);s.send_header('Content-Type',t);s.send_header('Content-Length',len(d));s.end_headers();s.wfile.write(d)
        except OSError:pass
class S(socketserver.ThreadingMixIn,http.server.HTTPServer):daemon_threads=True
S(('127.0.0.1',8098),H).serve_forever()
