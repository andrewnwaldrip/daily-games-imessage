import base64, json, os, subprocess, time
import urllib.request, urllib.error
def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b'=').decode()
key = base64.b64decode(os.environ['ASC_KEY_P8_BASE64'])
open('/tmp/asc.p8','wb').write(key)
now = int(time.time())
head = {"alg":"ES256","kid":os.environ['ASC_KEY_ID'],"typ":"JWT"}
pay = {"iss":os.environ['ASC_ISSUER_ID'],"iat":now,"exp":now+1200,
       "aud":"appstoreconnect-v1"}
msg = (b64(json.dumps(head).encode()) + '.' +
       b64(json.dumps(pay).encode())).encode()
der = subprocess.check_output(
    ["openssl","dgst","-sha256","-sign","/tmp/asc.p8"], input=msg)
i = 2
if der[1] & 0x80:
    i = 2 + (der[1] & 0x7f)
rl = der[i+1]; r = der[i+2:i+2+rl]; j = i+2+rl
sl = der[j+1]; s = der[j+2:j+2+sl]
raw = r.lstrip(b'\x00').rjust(32,b'\x00')
raw += s.lstrip(b'\x00').rjust(32,b'\x00')
tok = msg.decode() + '.' + b64(raw)
def req(method, path, body=None):
    data = json.dumps(body).encode() if body else None
    rq = urllib.request.Request(
        'https://api.appstoreconnect.apple.com' + path,
        method=method, data=data,
        headers={'Authorization':'Bearer '+tok,
                 'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(rq) as resp:
            return resp.status, json.loads(resp.read() or b'{}')
    except urllib.error.HTTPError as e:
        print(method, path, e.code, e.read().decode())
        raise
st, apps = req('GET',
    '/v1/apps?filter[bundleId]=com.drewhou.dailygames')
print('apps', st, json.dumps(apps)[:500])
appid = apps['data'][0]['id']
def infos(label):
    st, res = req('GET',
        f'/v1/apps/{appid}/appInfos?include=primaryCategory')
    print(label, st, json.dumps(res)[:2000])
    return res
res = infos('appInfos before')
for info in res['data']:
    iid = info['id']
    body = {'data': {'type': 'appInfos', 'id': iid,
        'relationships': {'primaryCategory': {'data':
        {'type': 'appCategories', 'id': 'ENTERTAINMENT'}}}}}
    st, out = req('PATCH', f'/v1/appInfos/{iid}', body)
    print('PATCH category', iid, st, json.dumps(out)[:1000])
infos('appInfos after')
