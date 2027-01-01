import Foundation

// JavaScript that makes the pages of the server see the app the same way as in the Android app:
// window.NextViewAndroid (the "door") and window.NextViewDesktop (what the page's own player talks to).
enum Shims {
    /// The door for the server's pages. __NV_INIT__ is replaced by {"bright":50,"vol":-1,"version":"0.2.0"}.
    static let page = #"""
    (function(){
    if(window.NextViewDesktop||window.__nvShim)return;window.__nvShim=1;
    var I=__NV_INIT__;
    var P=function(m,d){try{window.webkit.messageHandlers.nv.postMessage({m:m,d:d})}catch(e){}};
    var br=I.bright,vol=I.vol,live=false;
    window.__nvSetVol=function(v){vol=v};
    window.__nvSetBright=function(v){br=v};
    window.NextViewAndroid={
      player:function(){return true},
      version:function(){return I.version},
      play:function(j){live=true;P('play',j)},
      command:function(j){P('command',j)},
      stop:function(){live=false;P('stop',null)},
      sysVol:function(){return vol},
      rect:function(j){P('rect',j)},
      full:function(on){P('full',!!on)},
      home:function(){P('home',null)},
      bright:function(p){if(p===-1)return br;if(p<0){P('bright',-2);return br}br=Math.max(2,Math.min(100,p));P('bright',br);return br},
      lock:function(on){P('lock',!!on)},
      cast:function(){if(!live)return false;P('cast',null);return true},
      canCast:function(){return true}
    };
    var A=window.NextViewAndroid,on=I.player;
    // The library is drawn: the app takes its logo away.
    (function(){var n=0,h=setInterval(function(){var r=document.getElementById('nextview-app');
      if((r&&r.firstElementChild&&!r.querySelector('.vr-loading'))||++n>400){clearInterval(h);requestAnimationFrame(function(){P('drawn',null)})}},30)})();
    window.__nvDoneHook=function(){live=false};
    // Upright and not full screen: the player's bars stay (the picture is not under them), they hide only in full screen or sideways.
    (function(){var css=function(){try{var P='.vr-player:not(.vr-fakefs):not(.vr-touch-locked)',Q='.vr-party:not(.vr-party-fakefs):not(.vr-touch-locked)',s=document.createElement('style');
    s.textContent='@media (orientation:portrait){'
    +P+' .vr-player-top.vr-player-top,'+P+' .vr-controls.vr-controls,'+Q+' .vr-party-controls.vr-party-controls,'+Q+' .vr-party-title.vr-party-title,'+Q+' .vr-party-close.vr-party-close{opacity:1!important}'
    +P+' .vr-controls.vr-controls,'+Q+' .vr-party-controls.vr-party-controls,'+Q+' .vr-party-close.vr-party-close{pointer-events:auto!important}'
    +P+'.nvp.nvp .vr-subs:not([data-pos=top]):not([data-pos=high]),'+Q+'.nvp.nvp .vr-party-ownsubs[data-pos=low],'+Q+'.nvp.nvp .vr-party-ownsubs[data-pos=mid]{bottom:calc(var(--nvp-over,100px) + 14px)}}';
    var L='max(env(safe-area-inset-left,0px),var(--nv-sl,0px))',R='max(env(safe-area-inset-right,0px),var(--nv-sr,0px))',F=function(x){return '.vr-player.vr-fakefs '+x+',.vr-party.vr-party-fakefs '+x};
    s.textContent+=F('.vr-controls.vr-controls.vr-controls')+','+F('.vr-party-controls.vr-party-controls.vr-party-controls')+'{left:calc(14px + '+L+');right:calc(14px + '+R+')}'
    +F('.vr-player-top')+','+F('.vr-party-title')+'{box-sizing:border-box;border-left:var(--nv-sl,0px) solid transparent!important;border-right:var(--nv-sr,0px) solid transparent!important}'
    +F('.vr-party-close.vr-party-close.vr-party-close')+','+F('.vr-touch-lock.vr-touch-lock.vr-touch-lock')+'{right:calc(14px + '+R+')!important}';
    document.documentElement.appendChild(s)}catch(e){}};
    if(document.documentElement&&document.readyState!=='loading')css();else document.addEventListener('DOMContentLoaded',css)})();
    if(!on)return;
    // The library stands on "Auto": the app then fits the size to the connection itself (in a room the page asks for no size).
    (function(){var was=null,tell=function(){var a=false;try{a=location.pathname.indexOf('/party/')<0&&JSON.parse(localStorage.getItem('nextview.quality')||'"auto"')==='auto'}catch(e){}
      if(a!==was){was=a;P('auto',a)}};
      tell();setInterval(tell,1000);var play=A.play,cmd=A.command;A.play=function(j){tell();return play.call(A,j)};A.command=function(j){tell();return cmd.call(A,j)}})();
    // Picture in picture: for the app's film the app opens the small window; a film the page plays itself uses the iPhone's own way.
    try{(function(){var V=HTMLVideoElement.prototype,old=V.requestPictureInPicture,mine=null,wait=null;
    var ev=function(v,n){try{v.dispatchEvent(new Event(n,{bubbles:true}))}catch(e){}};
    window.__nvPip=function(open,bad){var w=wait,v=mine;
      if(open){if(w){wait=null;mine=w.v;w.ok({width:0,height:0})}if(mine)ev(mine,'enterpictureinpicture')}
      else{mine=null;if(w){wait=null;w.no(new Error('picture in picture'))}if(v)ev(v,'leavepictureinpicture')}};
    V.requestPictureInPicture=function(){var v=this;
      if(live)return new Promise(function(ok,no){if(wait)wait.no(new Error('again'));wait={v:v,ok:ok,no:no};P('pip',true)});
      if(old)return old.call(v);
      if(v.webkitSetPresentationMode&&v.webkitSupportsPresentationMode&&v.webkitSupportsPresentationMode('picture-in-picture')){v.webkitSetPresentationMode('picture-in-picture');return Promise.resolve({})}
      return Promise.reject(new Error('picture in picture'))};
    Object.defineProperty(document,'pictureInPictureEnabled',{configurable:true,get:function(){return true}});
    var el=Object.getOwnPropertyDescriptor(Document.prototype,'pictureInPictureElement'),out=document.exitPictureInPicture;
    Object.defineProperty(document,'pictureInPictureElement',{configurable:true,get:function(){return mine||(el&&el.get?el.get.call(document):null)}});
    document.exitPictureInPicture=function(){if(mine){P('pip',false);return Promise.resolve()}return out?out.call(document):Promise.resolve()}})()}catch(e){}
    try{Element.prototype.requestFullscreen=undefined;Element.prototype.webkitRequestFullscreen=undefined;Element.prototype.webkitRequestFullScreen=undefined;
    HTMLVideoElement.prototype.webkitEnterFullscreen=undefined;HTMLVideoElement.prototype.webkitEnterFullScreen=undefined}catch(e){}
    var full=false,look=function(){var f=!!document.querySelector('.vr-fakefs,.vr-party-fakefs');if(f!==full){full=f;try{A.full(f)}catch(e){}}};
    var start=function(){try{var st=document.createElement('style');
    st.textContent='html.nv-under .vr-player.vr-fakefs.nv-clear,html.nv-under .vr-party.vr-party-fakefs.nv-clear{background:transparent!important}';
    document.documentElement.appendChild(st);new MutationObserver(look).observe(document.documentElement,{attributes:true,attributeFilter:['class'],subtree:true,childList:true});look()}catch(e){}};
    if(document.documentElement&&document.readyState!=='loading')start();else document.addEventListener('DOMContentLoaded',start);
    window.__nvFullOff=function(){var w=document.querySelector('.vr-party-fakefs');if(w){w.classList.remove('vr-party-fakefs');return}
    if(document.querySelector('.vr-fakefs'))document.dispatchEvent(new KeyboardEvent('keydown',{key:'f',code:'KeyF',bubbles:true}))};
    var done=null,cur=0,fns=[];
    window.__nvState=function(st){for(var i=0;i<fns.length;i++){try{fns[i](st)}catch(e){}}};
    window.__nvDone=function(id,r){live=false;if(id!==cur)return;var d=done;done=null;if(d)d(r||{})};
    window.NextViewDesktop={version:6,android:true,ios:true,under:true,player:true,embed:true,pageSubs:true,all:true,vsize:true,fsubs:true,
    play:function(o){return new Promise(function(res){var old=done;done=res;cur++;if(old)old({position:-1});
    try{var q={};for(var k in (o||{}))q[k]=o[k];q.id=cur;A.play(JSON.stringify(q))}catch(e){done=null;res({failed:true,reason:'bridge'})}})},
    command:function(c){try{A.command(JSON.stringify(c))}catch(e){}return Promise.resolve(true)},
    sysvol:function(){try{return A.sysVol()}catch(e){return -1}},
    stop:function(){var d=done;done=null;cur++;try{A.stop()}catch(e){}if(d)d({position:-1});return Promise.resolve(true)},
    onState:function(fn){if(typeof fn!=='function')return function(){};fns.push(fn);return function(){var i=fns.indexOf(fn);if(i>=0)fns.splice(i,1)}},
    rect:function(r){try{A.rect(r?JSON.stringify({x:r.x,y:r.y,w:r.w,h:r.h,iw:(document.documentElement.getBoundingClientRect().width||window.innerWidth),ih:window.innerHeight}):'')}catch(e){}}
    };})();
    """#

    /// The address of the film a TV can open without a login (AirPlay): the server signs one for the film, valid for 12 hours;
    /// in a room the addresses are signed already. Runs in the page: `url`, `id` (the film), `aid` (sound track, from 1), `at` (second),
    /// `asIs`: the TV gets HEVC and HDR as they are, nothing is converted;
    /// `so`: the subtitles come so many tenths of a second later, null = none (they are in the list: a TV shows only what is in the stream);
    /// `burn`: the subtitle the server draws into the picture ("emb-2", "side-123"), '' = none: the film is then converted, in Full HD unless a size is picked;
    /// `stage`: "name/0" = the film several times in one list (server 0.0.96), so that a change is only a jump: "name/3" = the address that
    /// gives the 4th copy what is asked for now; '' = not that way;
    /// `all`: every sound track in the list;
    /// `size`: [height, kbit/s, the largest height on Auto, the width of the picture the phone showed], 0 = any;
    /// a 4K picture never goes to the TV (2K arrived there, 4K stayed black): it gets a smaller size of the film; `tv`: a name for this TV, so that the server converts a film for it only once.
    static let signed = #"""
    try{
      if(!window.NextViewStage)stage='';
      const u=new URL(url,location.href),q=u.searchParams,subs=so===null?'':burn?'&burn='+burn+'&so='+so:'&subs=1&so='+so;
      if(u.host!==location.host)return /\.m3u8$/i.test(u.pathname)?u.href:'';
      let m=u.pathname.match(/^(.*\/apps\/nextview\/api)\/cast\/(\w+)\/([^\/]+)/),base,kind='',tok;
      if(m){base=m[1];kind=m[2];tok=m[3]}
      else{
        m=u.pathname.match(/^(.*\/apps\/nextview\/api)\/(\w+)\//);
        if(m){base=m[1];kind=m[2]}else base=OC.generateUrl('/apps/nextview/api');
        if(kind==='tv')return /\.m3u8$/i.test(u.pathname)?u.href:'';
        const f=id||(u.pathname.match(/\/(\d+)(?:\/|$)/)||[])[1];
        if(!f)return '';
        const r=await fetch(base+'/cast/token/'+f,{credentials:'same-origin',headers:{requesttoken:OC.requestToken,Accept:'application/json'}});
        if(!r.ok)return '';
        tok=String((await r.json()).file||'').split('?')[0].split('/').pop();
      }
      if(!tok)return '';
      const z=size[0],top=size[2];
      if(kind==='abr'&&!burn&&!stage){if(z)q.set('max',z);if(so!==null){q.set('subs','1');q.set('so',so)}return u.href}
      if(kind==='abr'&&z)q.set('q','h'+z);
      const to=location.origin+base+'/cast/';
      if(kind==='cut'){
        let a=q.get('a')||'0';
        // Every sound track in it, the asked one first to be heard: the app changes it in the running film. (`num`: server 0.0.90.)
        const each=all&&q.get('all')==='1'&&aid>0,opened=a;
        if(q.get('all')==='1'&&aid>1){
          // The list holds every sound track: the asked one is found by its place in it.
          const t=await(await fetch(u.href,{credentials:'same-origin'})).text();
          const l=t.split('\n').filter(function(x){return x.indexOf('#EXT-X-MEDIA:')===0&&x.indexOf('TYPE=AUDIO')>0})[aid-1]||'',n=l.match(/URI="[^"]*\/a(\d+)\/index/);
          if(n)a=String(+n[1]%500);
        }
        // The size picked on the page, by its place in the film's list; on Auto up to the largest one the page allows.
        let only=q.get('only')||'',max=q.get('max')||'',less=false,less2=false,none=!!(burn||stage);
        {
          const l=(await(await fetch(u.href,{credentials:'same-origin'})).text()).split('\n'),v=[];
          l.forEach(function(x,i){if(x.indexOf('#EXT-X-STREAM-INF:')!==0)return;
            const h=+(x.match(/RESOLUTION=\d+x(\d+)/)||[])[1]||0,k=(+(x.match(/AVERAGE-BANDWIDTH=(\d+)/)||x.match(/BANDWIDTH=(\d+)/)||[])[1]||0)/1000,d=(String(l[i+1]).match(/\/(v\d+)\/index/)||[])[1];
            if(d)v.push({h:h,k:k,d:d})});
          if(z&&v.length){
            v.sort(function(x,y){return Math.abs(x.h-z)-Math.abs(y.h-z)||(size[1]?Math.abs(x.k-size[1])-Math.abs(y.k-size[1]):0)});
            only=v[0].d;max='';less=v.some(function(x){return x.h>v[0].h});
          }else if(top&&v.length){
            const f=v.filter(function(x){return x.h<=top+8}).map(function(x){return +x.d.slice(1)});
            if(f.length&&f.length<v.length)max=String(Math.max.apply(null,f));
          }
          // (one size by name, not a ceiling: with nothing from 720 up below a ceiling the server gives the size above it)
          const n=v.map(function(x){return +x.d.slice(1)}),ok=n.filter(function(x){return x>=720&&x<=1440});
          if(only?+only.slice(1)>1440:n.some(function(x){return x>1440&&(!max||x<=+max||!ok.some(function(y){return y<=+max}))})){
            max='';if(ok.length)only='v'+Math.max.apply(null,ok);else none=true;
          }
          // The smaller sizes stay in the list below the wanted one: a TV whose line gets slow goes on in a smaller one instead of standing.
          less2=!!only&&+only.slice(1)>=720&&n.some(function(x){return x<+only.slice(1)});
        }
        const c=to+'cut/'+tok+'/master.m3u8?a='+(each?opened:a)+(each?'&all=1&num='+aid:'')+(asIs?'':'&no=hevc')+(less2?'&max='+only.slice(1):only?'&only='+encodeURIComponent(only):'')+(max?'&max='+encodeURIComponent(max):'')+subs+(at>1?'&from='+at.toFixed(2):'');
        // (cut in HEVC only and the TV does not take it: the server converts the film itself)
        if(!none&&(asIs||(await fetch(c,{credentials:'same-origin'})).ok))return c;
        aid=+a+1;q.delete('audio');if(stage&&!burn&&!less)q.delete('q');else if(burn||stage)only?q.set('q','h'+only.slice(1)):q.delete('q');else if(less)q.set('q','h'+only.slice(1));else q.delete('q');
      }
      // How large the film is: what the phone showed, or what the server says.
      let how=q.get('q')||'original',wide=size[3]||0;
      const pick=+(how.match(/^h(\d+)$/)||[])[1]||0;
      if(!pick&&wide<=2600&&!stage){
        const f=id||(u.pathname.match(/\/api\/\w+\/(\d+)(?:\/|$)/)||[])[1];
        if(f)try{const r=await fetch(base+'/media/'+f,{credentials:'same-origin',headers:{requesttoken:OC.requestToken,Accept:'application/json'}});
          if(r.ok){const i=await r.json();wide=Math.max(wide,i.width||0,(i.height||0)*16/9)}}catch(e){}
      }
      // The second try (not as it is): never more than Full HD.
      if(pick?pick>(asIs?1440:1080):!asIs||burn||stage||wide>2600)how=stage&&asIs&&(burn||/^(x|t|one)$/.test(stage.split('/')[2]||''))?'h1440':'h1080'; // (the server never makes it larger than the film)
      if(size[4]&&+how.slice(1)>size[4])how='h'+size[4];
      const s=q.has('audio')?q.get('audio'):String(Math.max(0,aid-1));
      // stage: "name/0" = a new showing ("name/0/t": on a TV; "name/0/x": there, but not the film's own picture), "name/K/two" or "name/K/one" = the change after copy K.
      // In a list of two kinds the even copies hold the film's own picture (nothing to convert), the odd ones a converted one.
      const st=stage.split('/'),own=!!stage&&asIs&&(!pick||pick>1440)&&!size[4]&&!burn&&st[2]!=='x'&&st[2]!=='one';
      let where='',orig=own?'&orig=1':'';
      if(stage){
        if(st[1]==='0'&&(!st[2]||st[2]==='x'||st[2]==='t'))where=st[0]+'/index.m3u8';
        else{let k=+st[1]+1;if(st[2]==='two'&&(k%2===0)!==own)k++;where=st[0]+'/'+k+'/set'}
      }
      const end='?start='+Math.max(0,at).toFixed(2)+'&q='+encodeURIComponent(how)+'&audio='+encodeURIComponent(s)+'&caps='+(asIs?'hevc,hevc10,hdr,':'')+'noav1,novp9'+subs+'&tv='+tv;
      let no='';
      if(!orig&&stage&&!burn)no=size[4]?'slow line':st[2]==='x'?'TV refused':st[2]==='one'?'as before':'';
      // (Never for a TV: it looks at the beginning of a list first, there stands the film's own picture, and it did not open the list at all.)
      const two2=!!stage&&!own&&asIs&&st[2]!=='x'&&st[2]!=='t'&&/index/.test(where);
      if(two2)orig='&two=1';
      if(orig&&/index/.test(where)){
        // May this film go as it is? (An older server answers with the list itself.)
        let two=false;
        try{const r=await fetch(to+'stage/'+tok+'/'+where+end+orig+'&look=1',{credentials:'same-origin'});if(r.ok&&/json/.test(r.headers.get('content-type')||'')){const j=await r.json();two=j.two===true;no=j.why||''}}catch(e){}
        if(!two)orig='';
      }
      if(stage)return to+'stage/'+tok+'/'+where+end+orig+(no?'&why='+encodeURIComponent(no):'');
      return to+'hls/'+tok+'/index.m3u8'+end;
    }catch(e){return ''}
    """#

    /// The film's poster as base64 (at most 2 MB), or an empty text. Only from the person's own server. Runs in the page.
    static let poster = #"""
    try{
      const u=new URL(url,location.href);
      if(u.host!==location.host)return '';
      const r=await fetch(u.href,{credentials:'same-origin'});
      if(!r.ok||!/^image\//.test(r.headers.get('content-type')||''))return '';
      const b=new Uint8Array(await r.arrayBuffer());
      if(b.length>2e6)return '';
      let s='';for(let i=0;i<b.length;i+=8192)s+=String.fromCharCode.apply(null,b.subarray(i,i+8192));
      return btoa(s);
    }catch(e){return ''}
    """#

    /// The page keeps a silent <video> as its clock while the app's player shows the film. As a real sound it fought with VLC
    /// for the iPhone's sound: iOS stopped one of the two each time the other started, and the film stood and went by turns.
    /// So for that silent track the <video> becomes a clock made of code: same properties and events, no sound at all.
    static let clock = #"""
    (function(){
    if(window.__nvClock)return;window.__nvClock=1;
    var urls={},mk=URL.createObjectURL,proto=HTMLMediaElement.prototype,src=Object.getOwnPropertyDescriptor(proto,'src');
    URL.createObjectURL=function(b){var u=mk.apply(URL,arguments);
      try{if(b&&b.type==='audio/wav'&&b.size>4044)urls[u]=(b.size-44)/4000}catch(e){}return u};
    function now(){return performance.now()/1000}
    function off(v){var c=v.__nvc;if(!c)return;v.__nvc=null;clearInterval(c.t);c.dead=true;c.names.forEach(function(n){try{delete v[n]}catch(e){}})}
    function on(v,u){
      off(v);try{proto.pause.call(v)}catch(e){}
      if(v.hasAttribute('src')){Element.prototype.removeAttribute.call(v,'src');try{proto.load.call(v)}catch(e){}}
      var c=v.__nvc={names:[],dur:urls[u],pos:0,at:0,rate:1,paused:true,ready:0,seeking:0,ended:false,muted:v.muted,vol:v.volume,load:0,t:0,dead:false};
      function fire(n){if(!c.dead)v.dispatchEvent(new Event(n))}
      function later(f){setTimeout(function(){if(!c.dead)f()},0)}
      function time(){return Math.min(c.dur,c.paused||!c.ready?c.pos:c.pos+(now()-c.at)*c.rate)}
      function mark(){c.pos=time();c.at=now()}
      function tick(){if(c.paused||!c.ready)return;if(time()>=c.dur){c.pos=c.dur;c.paused=true;c.ended=true;clearInterval(c.t);fire('timeupdate');fire('pause');fire('ended');return}if(!c.seeking)fire('timeupdate')}
      function run(){clearInterval(c.t);c.t=setInterval(tick,250)}
      function open(){var k=++c.load;c.ready=0;c.pos=0;c.at=now();c.ended=false;c.seeking=0;
        later(function(){if(k!==c.load)return;c.at=now();c.ready=4;fire('durationchange');fire('loadedmetadata');fire('loadeddata');fire('canplay');fire('canplaythrough');if(!c.paused)fire('playing')})}
      function prop(n,g,s){c.names.push(n);Object.defineProperty(v,n,{configurable:true,get:g,set:s||function(){}})}
      function fn(n,f){c.names.push(n);Object.defineProperty(v,n,{configurable:true,writable:true,value:f})}
      function whole(){return{length:c.ready?1:0,start:function(){return 0},end:function(){return c.dur}}}
      prop('src',function(){return u},function(x){assign(v,x)});
      prop('currentSrc',function(){return u});
      prop('duration',function(){return c.ready?c.dur:NaN});
      prop('paused',function(){return c.paused});
      prop('ended',function(){return c.ended});
      prop('readyState',function(){return c.ready});
      prop('networkState',function(){return 1});
      prop('error',function(){return null});
      prop('seeking',function(){return c.seeking>0});
      prop('buffered',whole);prop('seekable',whole);
      prop('currentTime',time,function(x){x=Number(x);if(!isFinite(x))throw new TypeError('currentTime');
        c.pos=Math.max(0,Math.min(c.dur,x));c.at=now();if(!c.ready)return;c.ended=false;var k=++c.seeking;
        later(function(){fire('seeking');if(k!==c.seeking)return;c.seeking=0;fire('timeupdate');fire('seeked')})});
      prop('playbackRate',function(){return c.rate},function(x){x=Number(x);if(!(x>0)||x===c.rate)return;mark();c.rate=x;later(function(){fire('ratechange')})});
      prop('volume',function(){return c.vol},function(x){x=Number(x);if(!(x>=0&&x<=1)||x===c.vol)return;c.vol=x;later(function(){fire('volumechange')})});
      prop('muted',function(){return c.muted},function(x){x=!!x;if(x===c.muted)return;c.muted=x;later(function(){fire('volumechange')})});
      fn('play',function(){if(c.ended){c.pos=0;c.ended=false}
        if(c.paused){c.at=now();c.paused=false;run();later(function(){fire('play');if(c.ready&&!c.paused)fire('playing')})}
        return Promise.resolve()});
      fn('pause',function(){if(c.paused)return;mark();c.paused=true;clearInterval(c.t);later(function(){fire('timeupdate');fire('pause')})});
      fn('load',open);
      fn('getAttribute',function(n){return String(n).toLowerCase()==='src'?u:Element.prototype.getAttribute.call(v,n)});
      fn('hasAttribute',function(n){return String(n).toLowerCase()==='src'||Element.prototype.hasAttribute.call(v,n)});
      fn('removeAttribute',function(n){if(String(n).toLowerCase()==='src')off(v);Element.prototype.removeAttribute.call(v,n)});
      fn('setAttribute',function(n,x){if(String(n).toLowerCase()==='src')assign(v,x);else Element.prototype.setAttribute.call(v,n,x)});
      open();
    }
    function assign(v,x){if(Object.prototype.hasOwnProperty.call(urls,x))on(v,String(x));else{off(v);src.set.call(v,x)}}
    Object.defineProperty(proto,'src',{configurable:true,enumerable:true,get:src.get,set:function(x){assign(this,x)}});
    })();
    """#

    /// Tells the app whether the page has a talk open (voices of a room), so that the film's sound and the voices go together.
    static let voice = #"""
    (function(){
    var R=window.RTCPeerConnection;if(!R||window.__nvVoice)return;window.__nvVoice=1;
    var open=new Set(),last=false,t=0;
    function tell(){var on=open.size>0;clearTimeout(t);t=setTimeout(function(){if(on===last)return;last=on;try{window.webkit.messageHandlers.nv.postMessage({m:'voice',d:on})}catch(e){}},on?0:2000)}
    var P=new Proxy(R,{construct:function(T,a,n){var pc=Reflect.construct(T,a,n===P?T:n),close=pc.close;open.add(pc);tell();
      pc.close=function(){open.delete(pc);tell();return close.apply(pc,arguments)};return pc}});
    window.RTCPeerConnection=P;
    })();
    """#

    /// The door of the first screen (home.html). __NV_DATA__ is replaced by what the screen shows.
    static let home = #"""
    window.NVHome=(function(){
    var D=__NV_DATA__;
    var P=function(m,d){try{window.webkit.messageHandlers.nv.postMessage({m:m,d:d})}catch(e){}};
    function clean(s){s=(s||'').trim();if(!s)return '';if(!/^https?:\/\//i.test(s))s='https://'+s;
    s=s.replace(/\/(index\.php)?(\/apps\/.*|\/login.*)?$/i,'').replace(/\/+$/,'');var m=/^https?:\/\/([^\/?#]+)/i.exec(s);return m&&m[1]?s:''}
    var ROOM=/^(https?:\/\/[^\/]+(?:\/[^?#]*?)?)\/(?:index\.php\/)?apps\/nextview\/party\/([A-Za-z0-9_-]+)/i;
    return {
      data:function(){return JSON.stringify(D)},
      library:function(t){var s=clean(t);if(!s)return false;D.server=s;P('library',s);return true},
      signOut:function(){D.server='';P('signOut',null)},
      quit:function(){},
      option:function(n,on){P('option',{n:n,on:!!on})},
      playLocal:function(){},dropLocal:function(){},
      watch:function(id){P('watch',String(id))},
      room:function(t){t=(t||'').trim();if(!ROOM.test(t))return false;P('room',t);return true},
      forget:function(l){P('forget',l)},
      remember:function(j){P('remember',j)},
      player:function(on){P('player',!!on)},
      paste:function(){P('paste',null);return ''}
    };})();
    document.addEventListener('DOMContentLoaded',function(){var s=document.createElement('style');
    s.textContent='#quit,#notes,#night,#direct{display:none!important}';document.head.appendChild(s)});
    """#

    /// Finds a password field on a page of the person's server: asks the app for a saved password and tells it what was typed.
    static let cred = #"""
    (function(){
    if(window.__nvCred)return;window.__nvCred=1;
    var P=function(m,d){try{window.webkit.messageHandlers.nv.postMessage({m:m,d:d})}catch(e){}};
    function pw(){return document.querySelector('input[type=password]')}
    function uf(p){var f=p.form||document;return f.querySelector('input[name=user],input#user,input[name=username],input[autocomplete=username],input[type=email],input[type=text]')}
    function setv(e,v){if(!e)return;var d=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value');d.set.call(e,v);
    e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}))}
    function btn(p){return (p.form||document).querySelector('button[type=submit],input[type=submit]')}
    function hook(){var p=pw();if(!p||p.__nvh)return;p.__nvh=1;
      var save=function(){var u=uf(p);if(p.value)P('credSave',{u:u?u.value:'',p:p.value,url:location.href})};
      if(p.form)p.form.addEventListener('submit',save,true);
      var b=btn(p);if(b)b.addEventListener('click',save,true);
      p.addEventListener('keydown',function(e){if(e.key==='Enter')save()},true);
      P('credAsk',{url:location.href,error:!!document.querySelector('.warning,.error,.message.error,.login-form .warning')})}
    window.__nvFill=function(u,pass,go){var p=pw();if(!p)return;setv(uf(p),u);setv(p,pass);
      if(go){var b=btn(p),f=p.form;setTimeout(function(){if(b)b.click();else if(f&&f.requestSubmit)f.requestSubmit()},200)}};
    hook();new MutationObserver(hook).observe(document.documentElement,{childList:true,subtree:true});
    })();
    """#
}
