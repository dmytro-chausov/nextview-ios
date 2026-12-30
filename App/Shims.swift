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
    window.__nvDoneHook=function(){live=false};
    if(!on)return;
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
    rect:function(r){try{A.rect(r?JSON.stringify({x:r.x,y:r.y,w:r.w,h:r.h,iw:window.innerWidth,ih:window.innerHeight}):'')}catch(e){}}
    };})();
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
