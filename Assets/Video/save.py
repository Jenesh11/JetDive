"""JetDive's one-video worker. Run in a private, empty staging directory with Python -I -S."""
import ipaddress
import json
import os
import re
from pathlib import Path
import sys
import time
from urllib.parse import urlsplit, parse_qs, quote_plus

# The app passes an absolute path to its user-installed video packages.
sys.path.insert(0, sys.argv[2])
import yt_dlp

def public_only(event, args):
    if event == 'socket.connect':
        address = args[1]
        if not isinstance(address, tuple):
            raise PermissionError("Expected an Internet address")
        ip = ipaddress.ip_address(address[0])
        if not ip.is_global or ip.is_multicast:
            raise PermissionError("Expected a public address")

def report(**fields):
    Path('.progress').write_text(json.dumps(fields))
    os.replace('.progress', 'status.json')

def select(formats, alternate):
    # Input formats arrive in ascending quality order. Prefer H.264 for Resolve.
    available = [f for f in formats if not f.get('has_drm') and
                 f.get('protocol') in ('http', 'https', 'm3u8_native', 'http_dash_segments') and
                 not (f.get('filesize') or 0) > 4 * 1024**3]
    def video(f):
        return f.get('vcodec') != 'none' and f.get('ext') in ('mov', 'mp4', 'm4v')
    def audio(f):
        return f.get('acodec') != 'none'
    def best(options):
        return max(options, key=lambda f: (str(f.get('vcodec')).startswith('avc'),
                                            f.get('height') or 0, f.get('protocol') == 'https', f.get('tbr') or 0),
                   default=None)
    combined = best([f for f in available if video(f) and audio(f)])
    picture = best([f for f in available if video(f) and not audio(f)])
    sounds = [f for f in reversed(available) if not video(f) and audio(f)
              and f.get('vcodec') == 'none' and f.get('ext') in ('m4a', 'mp4')]
    sound = max(sounds, key=lambda f: f.get('protocol') == 'https', default=None)
    prefer_pair = not combined or (picture and (picture.get('height') or 0) > (combined.get('height') or 0))
    if picture and sound and (not combined or bool(prefer_pair) != alternate):
        return [picture, sound]
    if combined:
        return [combined]
    if picture and not any(audio(f) for f in available):
        return [picture]
    return []

def ranked(entries, topic):
    """Rank a finite Creative Commons search sample. No claims about global trends."""
    words = re.findall(r'[^\W_]+', topic.casefold())
    def relevant(entry):
        title = ''.join(c for c in (entry.get('title') or '').casefold() if c.isalnum())
        if not all(word in title for word in words):
            return False
        return (re.fullmatch(r'[A-Za-z0-9_-]{11}', entry.get('id') or '') and
                not entry.get('is_live') and entry.get('live_status') not in ('is_live', 'is_upcoming') and
                10 <= (entry.get('duration') or 0) <= 1800 and (entry.get('view_count') or 0) > 0)
    return sorted((e for e in entries if e and relevant(e)), key=lambda e: e['view_count'], reverse=True)

def reusable(info):
    return (info.get('availability') == 'public' and not info.get('has_drm') and
            not info.get('is_live') and not info.get('is_upcoming') and
            'creative commons attribution' in (info.get('license') or '').casefold())

def pictures(formats):
    return [f for f in formats if f.get('ext') == 'mp4' and f.get('acodec') == 'none'
            and str(f.get('vcodec')).startswith('avc1') and 360 <= (f.get('height') or 0) <= 1080
            and f.get('protocol') == 'https' and not f.get('has_drm')
            and (f.get('filesize') or f.get('filesize_approx') or 0) <= 1024**3]

def choose(topic):
    if not topic or len(topic) > 140 or not any(c.isalnum() for c in topic):
        raise ValueError('Invalid topic')
    url = 'https://www.youtube.com/results?search_query=' + quote_plus(topic) + '&sp=EgIwAQ%253D%253D'
    opts = dict(quiet=True, no_warnings=True, cachedir=False, proxy='', socket_timeout=12,
                retries=1, extractor_retries=1, playlistend=15, extract_flat=True, skip_download=True)
    with yt_dlp.YoutubeDL(opts) as engine:
        rows = ranked(engine.extract_info(url, download=False)['entries'], topic)
    opts.update(extract_flat=False, noplaylist=True, js_runtimes={'node':{}}, remote_components=[],
                format='bestvideo[ext=mp4][acodec=none]', ignore_no_formats_error=True)
    for item in rows[:6]:
        link = 'https://www.youtube.com/watch?v=' + item['id']
        report(stage='Checking license · ' + str(item['view_count']) + ' views')
        try:
            with yt_dlp.YoutubeDL(opts) as engine:
                info = engine.extract_info(link, download=False)
        except yt_dlp.utils.DownloadError as error:
            if any(x in str(error).lower() for x in ['429', 'not a bot', 'rate limit']):
                raise
            continue
        if info and info.get('id') == item['id'] and reusable(info) and pictures(info.get('formats', [])):
            return dict(link=link, channel=info.get('channel') or info.get('uploader') or 'Unknown creator',
                        license=info['license'], duration=info.get('duration'), views=item['view_count'], compared=len(rows), title=info['title'])
    return None

def download(url, alternate, picked=None):
    parts = urlsplit(url)
    if not parts.hostname or parts.username or parts.password or parts.scheme != 'https':
        raise ValueError('HTTPS video required')
    paths = []
    updated = 0
    def progress(data):
        nonlocal updated
        if data['status'] == 'finished':
            paths.append(Path(data['filename']).name)
        elif data['status'] == 'downloading' and time.monotonic() - updated > 0.25:
            updated = time.monotonic()
            total = data.get('total_bytes') or data.get('total_bytes_estimate')
            count = data.get('downloaded_bytes') or 0
            report(part=len(paths), percent=min(100, int(100 * count / total)) if total else None,
                   mb=count // 1048576)
    def check(info, *, incomplete=False):
        if picked and not incomplete and not reusable(info):
            return 'Reuse license unavailable'
        if info.get('is_live') or info.get('is_upcoming') or info.get('has_drm'):
            return 'A finished, unrestricted video is required'
    flags = ['--ignore-config', '--no-plugin-dirs', '--no-remote-components',
             '--no-playlist', '--playlist-items', '1', '--no-cache-dir', '--quiet',
             '--no-progress', '--no-warnings', '--no-js-runtimes', '--js-runtimes', 'node',
             '--no-simulate', '--socket-timeout', '15', '--retries', '1', '--fragment-retries', '1',
             '--abort-on-unavailable-fragments', '--fixup', 'never', '--max-filesize', '4G',
             '--output', 'track-%(autonumber)03d.%(ext)s', '--proxy', '']
    if alternate and not any(parts.hostname == h or parts.hostname.endswith('.' + h)
                             for h in ['youtube.com', 'youtu.be', 'youtube-nocookie.com']):
        flags.append('--force-generic-extractor')
    opts = yt_dlp.parse_options(flags + ['--', url]).ydl_opts
    opts.update(format=lambda ctx: iter(select(ctx['formats'], alternate)),
                progress_hooks=[progress], match_filter=check)
    if picked:
        def silent(ctx):
            options = pictures(ctx['formats'])
            if options:
                yield max(options, key=lambda f: (f['height'], f.get('fps') or 0, f.get('tbr') or 0))
        opts.update(format=silent, max_filesize=1024**3)
    with yt_dlp.YoutubeDL(opts) as engine:
        video = engine.extract_info(url, download=True)
    if len(paths) not in (1, 2) or not video:
        raise ValueError('No playable video')
    if picked:
        report(files=paths, **picked)
    else:
        report(title=str(video.get('title') or 'Video')[:120], files=paths)

if __name__ == '__main__':
    sys.addaudithook(public_only)
    try:
        source = sys.stdin.readline(8192).strip()
        if sys.argv[1] == 'popular':
            topic = parse_qs(urlsplit(source).query).get('search_query', [''])[0]
            pick = choose(topic)
            if not pick:
                report(error='no-reuse')
                sys.exit(1)
            download(pick['link'], False, pick)
        else:
            download(source, sys.argv[1] == 'alternate')
    except Exception as exc:
        message = str(exc).lower()
        code = 'unavailable'
        if any(word in message for word in ('sign in', 'login', 'private video', 'drm', '403', '429', 'not a bot')):
            code = 'restricted'
        elif 'disk space' in message:
            code = 'space'
        elif 'certificate_verify_failed' in message:
            code = 'certificate'
        report(error=code)
        sys.exit(1)
