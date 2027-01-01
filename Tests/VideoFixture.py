"""Offline transport for the video worker. Never included in JetDive.app."""
import io
import sys
from pathlib import Path
import time

here = Path(__file__).parent
sys.path.insert(0, str(here))
import worker
from yt_dlp.networking import Response

def fixture(engine, request):
    url = request.url if hasattr(request, "url") else request
    assert url.startswith("https://fixture.example/"), url
    if url.endswith('/slow.mp4'):
        time.sleep(15)
    data = (here / "sample.mp4").read_bytes()
    if url.endswith('/alternate.mp4') and sys.argv[1] == "primary":
        data = b'not an MP4'
    return Response(io.BytesIO(data), url, {'Content-Type':'video/mp4','Content-Length':str(len(data))})

split = [
    dict(ext='mp4',vcodec='avc1',acodec='none',height=1080,protocol='https'),
    dict(ext='m4a',vcodec='none',acodec='aac',protocol='https')]
merged = dict(ext='mp4',vcodec='avc1',acodec='aac',height=360,protocol='https')
assert worker.select([*split,merged],False) == split
assert worker.select([*split,merged],True) == [merged]
assert worker.select([dict(merged,has_drm=True)],False) == []
assert worker.pictures([*split,merged,dict(split[0],has_drm=True)]) == [split[0]]
row = dict(id='12345678901', title='GTA6', duration=200, view_count=12)
top = dict(row,id='abcdefghijk',view_count=87)
assert worker.ranked([row, top, dict(top,title='GTA V'), dict(top,is_live=True),
                      dict(top,id='../escape'),dict(top,duration=7200)], 'GTA 6') == [top,row]
cc = dict(availability='public',license='Creative Commons Attribution license (reuse allowed)')
assert worker.reusable(cc)
for change in [dict(has_drm=True),dict(availability='private'),dict(license='Standard YouTube License')]:
    assert not worker.reusable(dict(cc,**change))
worker.yt_dlp.YoutubeDL.urlopen = fixture
worker.download(sys.stdin.readline().strip(), sys.argv[1] == 'alternate')
