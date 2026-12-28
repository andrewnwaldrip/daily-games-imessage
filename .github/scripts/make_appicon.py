import json, os, pathlib, shutil, subprocess
src = 'MessagesExtension/Assets.xcassets/'
src += 'iMessage App Icon.stickersiconset/icon-1024x1024.png'
dst = 'MessagesExtension/Assets.xcassets/'
dst += 'iMessage App Icon.appiconset'
os.makedirs(dst, exist_ok=True)
shutil.copy(src, dst + '/icon-1024x1024.png')
for n in (120, 180, 167, 152):
    out = f'{dst}/icon-{n}x{n}.png'
    subprocess.run(['sips','-z',str(n),str(n),src,'--out',out],
                   check=True, capture_output=True)
def img(idiom, size, scale, fn):
    return {'idiom':idiom,'size':size,'scale':scale,'filename':fn}
images = [
 img('iphone','60x60','2x','icon-120x120.png'),
 img('iphone','60x60','3x','icon-180x180.png'),
 img('ipad','83.5x83.5','2x','icon-167x167.png'),
 img('ipad','76x76','2x','icon-152x152.png'),
 img('ios-marketing','1024x1024','1x','icon-1024x1024.png')]
contents = {'images':images,
 'info':{'version':1,'author':'xcode'}}
with open(dst + '/Contents.json','w') as f:
    json.dump(contents, f, indent=2)
print(os.listdir(dst))
os.rename('MessagesExtension/Assets.xcassets/iMessage App Icon.stickersiconset','MessagesExtension/Assets.xcassets/StickersIcon.stickersiconset')
q=pathlib.Path('MessagesExtension/Info.plist'); u=q.read_text()
u=u.replace('<string>iMessage App Icon</string>','<string>StickersIcon</string>')
q.write_text(u)
