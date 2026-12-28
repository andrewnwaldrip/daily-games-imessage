import glob, os, subprocess
src = ('MessagesExtension/Assets.xcassets/'
 'iMessage App Icon.stickersiconset/icon-1024x768.png')
if not os.path.exists(src):
    src = ('MessagesExtension/Assets.xcassets/'
     'StickersIcon.stickersiconset/icon-1024x768.png')
appex = glob.glob('build/**/*.appex', recursive=True)
print('appex', appex)
dst = appex[0]
sizes = [(54,40),(64,48),(81,60),(96,72),
         (134,100),(148,110),(180,135)]
for w,h in sizes:
    names = [f'iMessage App Icon{w}x{h}.png',
             f'StickersIcon{w}x{h}.png',
             f'icon-{w}x{h}.png']
    for name in names:
        subprocess.run(['sips','-z',str(h),str(w),src,
          '--out',os.path.join(dst,name)],
          check=True, capture_output=True)
print(sorted(os.listdir(dst)))
