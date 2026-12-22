"""Read only approved Claude processes; emit comparisons, never credentials."""
import sys

if (sys.implementation.name != 'cpython' or sys.version_info.major != 3
        or sys.maxsize != 2**63 - 1):
    raise SystemExit(125)

import ctypes
from ctypes import wintypes as w
import argparse
import json
import os
import pathlib
import struct
import threading
from urllib.parse import urlsplit

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('pid', type=int)
parser.add_argument('--local-service-path', help='Exact image of a connected loopback service to verify.')
parser.add_argument('--local-service-started', type=int, help='Expected process creation FILETIME.')
parser.add_argument('--timeout-seconds', type=float, default=10.0,
                    help='Read deadline, at most 10 seconds; timeout exits 124 without evidence.')
args = parser.parse_args()
if bool(args.local_service_path) != (args.local_service_started is not None):
    parser.error('local service evidence requires both image and creation time')
if not 0 < args.timeout_seconds <= 10:
    parser.error('timeout-seconds must be greater than zero and at most 10')
# A daemon watchdog also bounds native calls that cannot be cancelled by Python.
# It exits only this reader and emits no partial environment or credentials.
watchdog = threading.Timer(args.timeout_seconds, lambda: os._exit(124))
watchdog.daemon = True
watchdog.start()
root = pathlib.Path(__file__).resolve().parent
state = json.loads((root / 'private' / 'deployment.json').read_text(encoding='utf-8-sig'))
pid = args.pid
k = ctypes.WinDLL('kernel32', use_last_error=True)
nt = ctypes.WinDLL('ntdll')
k.OpenProcess.argtypes = [w.DWORD, w.BOOL, w.DWORD]
k.OpenProcess.restype = w.HANDLE
k.CloseHandle.argtypes = [w.HANDLE]
k.QueryFullProcessImageNameW.argtypes = [w.HANDLE, w.DWORD, w.LPWSTR, ctypes.POINTER(w.DWORD)]
k.ReadProcessMemory.argtypes = [w.HANDLE, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t)]
k.GetProcessTimes.argtypes = [w.HANDLE] + [ctypes.POINTER(w.FILETIME)] * 4

class BasicInfo(ctypes.Structure):
    _fields_ = [('exit', w.LONG), ('peb', ctypes.c_void_p), ('affinity', ctypes.c_size_t),
                ('priority', w.LONG), ('pid', ctypes.c_size_t), ('parent', ctypes.c_size_t)]

nt.NtQueryInformationProcess.argtypes = [w.HANDLE, w.ULONG, ctypes.c_void_p, w.ULONG, ctypes.POINTER(w.ULONG)]
nt.NtQueryInformationProcess.restype = w.LONG
h = k.OpenProcess(0x410, False, pid)
if not h:
    raise OSError('Approved process cannot be opened for read-only evidence.')

def read(address, size):
    buf = ctypes.create_string_buffer(size)
    count = ctypes.c_size_t()
    if not k.ReadProcessMemory(h, address, buf, size, ctypes.byref(count)):
        raise OSError('Process environment evidence unavailable.')
    return buf.raw[:count.value]


PROXY_TOOL_NAMES = {
    'xray.exe', 'v2ray.exe', 'v2rayn.exe', 'sing-box.exe', 'clash.exe', 'mihomo.exe',
    'clash-verge.exe', 'privoxy.exe', 'tinyproxy.exe', 'squid.exe', 'mitmproxy.exe',
    'mitmdump.exe', 'mitmweb.exe', 'fiddler.exe', 'charles.exe', 'ssh.exe', 'plink.exe',
    'cloudflared.exe', 'ngrok.exe', 'frpc.exe', 'gost.exe', 'ss-local.exe', 'trojan.exe',
    'hysteria.exe',
}
INTERPRETER_NAMES = {
    'python.exe', 'pythonw.exe', 'node.exe', 'pwsh.exe', 'powershell.exe', 'cmd.exe',
    'bun.exe', 'deno.exe', 'ruby.exe', 'perl.exe', 'php.exe', 'java.exe', 'javaw.exe',
}
PYTHON_SIMPLE_FLAGS = set('bBdEiIOPqsSuvx')
NODE_SAFE_FLAGS = {
    '--no-warnings', '--no-deprecation', '--enable-source-maps', '--openssl-legacy-provider',
    '--preserve-symlinks', '--preserve-symlinks-main', '--trace-deprecation', '--trace-warnings',
    '--experimental-vm-modules', '--experimental-fetch', '--experimental-websocket',
}
NODE_SAFE_PREFIXES = (
    '--max-old-space-size=', '--max-semi-space-size=', '--dns-result-order=',
    '--unhandled-rejections=', '--title=', '--v8-pool-size=',
)


def read_unicode_string(parameters, offset):
    length, _, pointer = struct.unpack('<HH4xQ', read(parameters + offset, 16))
    if not 0 < length <= 32766 or length % 2:
        return ''
    return read(pointer, length).decode('utf-16-le')


def read_process_argv(parameters):
    raw = read_unicode_string(parameters, 0x70)
    if not raw:
        return []
    split = ctypes.WinDLL('shell32').CommandLineToArgvW
    split.argtypes = [w.LPCWSTR, ctypes.POINTER(ctypes.c_int)]
    split.restype = ctypes.POINTER(w.LPWSTR)
    count = ctypes.c_int()
    args_ptr = split(raw, ctypes.byref(count))
    if not args_ptr:
        return []
    try:
        return list(args_ptr[1:count.value])
    finally:
        k.LocalFree(ctypes.cast(args_ptr, ctypes.c_void_p))


def skip_python_flags(argv):
    i = 0
    while i < len(argv):
        tok = argv[i]
        if not tok.startswith('-') or len(tok) < 2:
            break
        if tok in ('-m', '-c', '--'):
            break
        if tok in ('-X', '-W'):
            if i + 1 >= len(argv):
                return len(argv)
            i += 2
            continue
        if len(tok) > 2 and tok[:2] in ('-X', '-W'):
            i += 1
            continue
        if all(ch in PYTHON_SIMPLE_FLAGS for ch in tok[1:]):
            i += 1
            continue
        break
    return i


def skip_node_flags(argv):
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok in NODE_SAFE_FLAGS or any(tok.startswith(prefix) for prefix in NODE_SAFE_PREFIXES):
            i += 1
            continue
        break
    return i


def standalone_web_server(argv, executable):
    """Classify a verified process's Windows argv, returning only a server kind."""
    image_name = pathlib.Path(executable).name.lower()
    if image_name == 'node.exe':
        idx = skip_node_flags(argv)
        if idx < len(argv):
            entry = pathlib.PureWindowsPath(argv[idx]).as_posix().lower()
            sub = argv[idx + 1].lower() if idx + 1 < len(argv) else ''
            if entry.endswith('/node_modules/vite/bin/vite.js') or entry == 'node_modules/vite/bin/vite.js':
                return 'vite'
            if (entry.endswith('/node_modules/next/dist/bin/next') or entry == 'node_modules/next/dist/bin/next') and sub in ('dev', 'start'):
                return 'next'
            if entry.endswith('/node_modules/webpack-dev-server/bin/webpack-dev-server.js') or entry == 'node_modules/webpack-dev-server/bin/webpack-dev-server.js':
                return 'webpack-dev-server'
            if (entry.endswith('/node_modules/webpack/bin/webpack.js') or entry == 'node_modules/webpack/bin/webpack.js') and sub == 'serve':
                return 'webpack-dev-server'
            if (entry.endswith('/node_modules/astro/astro.js') or entry == 'node_modules/astro/astro.js') and sub in ('dev', 'preview'):
                return 'astro'
            if (entry.endswith('/node_modules/nuxt/bin/nuxt.mjs') or entry == 'node_modules/nuxt/bin/nuxt.mjs') and sub in ('dev', 'preview'):
                return 'nuxt'
            if entry.endswith('/node_modules/http-server/bin/http-server') or entry == 'node_modules/http-server/bin/http-server':
                return 'node-http-server'
            if entry.endswith('/node_modules/serve/build/main.js') or entry == 'node_modules/serve/build/main.js':
                return 'node-serve'
            if entry.endswith('/node_modules/live-server/live-server.js') or entry == 'node_modules/live-server/live-server.js':
                return 'live-server'
    if image_name in ('python.exe', 'pythonw.exe'):
        idx = skip_python_flags(argv)
        if idx < len(argv):
            if argv[idx] == '-m' and idx + 1 < len(argv):
                mod = argv[idx + 1].lower()
                sub = argv[idx + 2].lower() if idx + 2 < len(argv) else ''
                if mod == 'http.server' and '--cgi' not in argv[idx + 2:]:
                    return 'python-http'
                if mod == 'uvicorn':
                    return 'uvicorn'
                if mod == 'fastapi' and sub in ('dev', 'run'):
                    return 'fastapi'
                if mod == 'flask' and sub == 'run':
                    return 'flask'
                if mod == 'streamlit' and sub == 'run':
                    return 'streamlit'
                if mod == 'hypercorn':
                    return 'hypercorn'
                if mod == 'waitress':
                    return 'waitress'
            elif not argv[idx].startswith('-'):
                entry = pathlib.PureWindowsPath(argv[idx]).as_posix().lower()
                script_name = pathlib.PureWindowsPath(argv[idx]).name.lower()
                sub = argv[idx + 1].lower() if idx + 1 < len(argv) else ''
                if script_name == 'manage.py' and sub == 'runserver':
                    return 'django'
                if entry.endswith('/scripts/uvicorn-script.py') or entry.endswith('/scripts/uvicorn'):
                    return 'uvicorn'
                if (entry.endswith('/scripts/fastapi-script.py') or entry.endswith('/scripts/fastapi')) and sub in ('dev', 'run'):
                    return 'fastapi'
                if (entry.endswith('/scripts/flask-script.py') or entry.endswith('/scripts/flask')) and sub == 'run':
                    return 'flask'
                if (entry.endswith('/scripts/streamlit-script.py') or entry.endswith('/scripts/streamlit')) and sub == 'run':
                    return 'streamlit'
                if entry.endswith('/scripts/hypercorn-script.py') or entry.endswith('/scripts/hypercorn'):
                    return 'hypercorn'
                if entry.endswith('/scripts/waitress-serve-script.py') or entry.endswith('/scripts/waitress-serve'):
                    return 'waitress'
    sub0 = argv[0].lower() if argv else ''
    if image_name == 'uvicorn.exe':
        return 'uvicorn'
    if image_name == 'fastapi.exe' and sub0 in ('dev', 'run'):
        return 'fastapi'
    if image_name == 'flask.exe' and sub0 == 'run':
        return 'flask'
    if image_name == 'streamlit.exe' and sub0 == 'run':
        return 'streamlit'
    if image_name == 'hypercorn.exe':
        return 'hypercorn'
    if image_name == 'waitress-serve.exe':
        return 'waitress'
    return ''


def extract_script_arg(argv, image_name):
    if image_name in ('python.exe', 'pythonw.exe'):
        idx = skip_python_flags(argv)
        if idx < len(argv) and not argv[idx].startswith('-'):
            return argv[idx]
        return ''
    if image_name == 'node.exe':
        idx = skip_node_flags(argv)
        if idx < len(argv) and not argv[idx].startswith('-'):
            return argv[idx]
        return ''
    for tok in argv:
        if not tok.startswith('-'):
            return tok
    return ''


def approved_local_preview(parameters, argv, executable):
    """Match an explicit machine-local preview entry by resolved executable and script path."""
    allowlist_path = root / 'private' / 'approved-local-previews.json'
    if not allowlist_path.is_file():
        return '', True
    try:
        doc = json.loads(allowlist_path.read_text(encoding='utf-8-sig'))
    except Exception:
        return '', True
    if not isinstance(doc, dict) or doc.get('SchemaVersion') != 1:
        return '', True
    entries = doc.get('Entries')
    if not isinstance(entries, list):
        return '', True
    try:
        exe_resolved = pathlib.Path(executable).resolve(strict=True)
    except Exception:
        return '', True
    image_name = exe_resolved.name.lower()
    if image_name in PROXY_TOOL_NAMES:
        return '', True
    is_interpreter = image_name in INTERPRETER_NAMES
    proc_script_resolved = None
    if is_interpreter:
        script_arg = extract_script_arg(argv, image_name)
        if not script_arg:
            return '', True
        candidate_path = pathlib.Path(script_arg)
        if not candidate_path.is_absolute():
            cwd = read_unicode_string(parameters, 0x38)
            if not cwd:
                return '', True
            candidate_path = pathlib.Path(cwd) / candidate_path
        try:
            proc_script_resolved = candidate_path.resolve(strict=True)
        except Exception:
            return '', True
        if not proc_script_resolved.is_file():
            return '', True
    for item in entries:
        if not isinstance(item, dict):
            continue
        name = str(item.get('Name') or '').strip()
        if not name or len(name) > 64 or not all(ch.isalnum() or ch in '._-' for ch in name):
            continue
        entry_exe = str(item.get('ExecutablePath') or '').strip()
        entry_script = str(item.get('ScriptPath') or '').strip()
        if not entry_exe:
            continue
        try:
            entry_exe_resolved = pathlib.Path(entry_exe).resolve(strict=True)
        except Exception:
            continue
        if entry_exe_resolved.name.lower() in PROXY_TOOL_NAMES or entry_exe_resolved != exe_resolved:
            continue
        if is_interpreter:
            if not entry_script:
                continue
            try:
                entry_script_resolved = pathlib.Path(entry_script).resolve(strict=True)
            except Exception:
                continue
            if not entry_script_resolved.is_file() or entry_script_resolved != proc_script_resolved:
                continue
        elif entry_script:
            script_arg = extract_script_arg(argv, image_name)
            if not script_arg:
                continue
            candidate_path = pathlib.Path(script_arg)
            if not candidate_path.is_absolute():
                cwd = read_unicode_string(parameters, 0x38)
                if not cwd:
                    continue
                candidate_path = pathlib.Path(cwd) / candidate_path
            try:
                if candidate_path.resolve(strict=True) != pathlib.Path(entry_script).resolve(strict=True):
                    continue
            except Exception:
                continue
        loopback_only = item.get('LoopbackOnly', True) is not False
        return name, loopback_only
    return '', True

try:
    image = ctypes.create_unicode_buffer(32768)
    length = w.DWORD(len(image))
    if not k.QueryFullProcessImageNameW(h, 0, image, ctypes.byref(length)):
        raise OSError('Process path could not be verified.')
    approved = [state['Desktop']['Path']] + state['CodePaths']
    approved_path = image.value.casefold() in [p.casefold() for p in approved]
    local_service_verified = False
    if args.local_service_path:
        # Resolve aliases such as uv's versionless Python junction before comparing.
        if pathlib.Path(image.value).resolve() != pathlib.Path(args.local_service_path).resolve():
            raise ValueError('Local service image changed.')
        times = [w.FILETIME() for _ in range(4)]
        if not k.GetProcessTimes(h, *(ctypes.byref(t) for t in times)):
            raise OSError('Local service creation time unavailable.')
        started = (times[0].dwHighDateTime << 32) | times[0].dwLowDateTime
        if started != args.local_service_started:
            raise ValueError('Local service process identity changed.')
        adv = ctypes.WinDLL('advapi32', use_last_error=True)
        adv.OpenProcessToken.argtypes = [w.HANDLE, w.DWORD, ctypes.POINTER(w.HANDLE)]
        adv.GetTokenInformation.argtypes = [w.HANDLE, ctypes.c_int, ctypes.c_void_p, w.DWORD, ctypes.POINTER(w.DWORD)]
        adv.ConvertSidToStringSidW.argtypes = [ctypes.c_void_p, ctypes.POINTER(w.LPWSTR)]
        k.LocalFree.argtypes = [ctypes.c_void_p]
        token = w.HANDLE()
        if not adv.OpenProcessToken(h, 8, ctypes.byref(token)):
            raise OSError('Local service owner unavailable.')
        try:
            size = w.DWORD()
            adv.GetTokenInformation(token, 1, None, 0, ctypes.byref(size))
            buf = ctypes.create_string_buffer(size.value)
            if not adv.GetTokenInformation(token, 1, buf, size, ctypes.byref(size)):
                raise OSError('Local service owner unavailable.')
            sid = w.LPWSTR()
            if not adv.ConvertSidToStringSidW(ctypes.c_void_p.from_buffer(buf), ctypes.byref(sid)):
                raise OSError('Local service owner unavailable.')
            try:
                if sid.value != state['UserSid']:
                    raise ValueError('Local service belongs to another account.')
            finally:
                k.LocalFree(ctypes.cast(sid, ctypes.c_void_p))
        finally:
            k.CloseHandle(token)
        local_service_verified = True
    elif not approved_path:
        raise ValueError('Refusing environment read outside approved Claude paths.')
    pbi = BasicInfo()
    returned = w.ULONG()
    if nt.NtQueryInformationProcess(h, 0, ctypes.byref(pbi), ctypes.sizeof(pbi), ctypes.byref(returned)) != 0:
        raise OSError('Process basic information unavailable.')
    params = int.from_bytes(read(pbi.peb + 0x20, 8), 'little')
    address = int.from_bytes(read(params + 0x80, 8), 'little')
    data = bytearray()
    for offset in range(0, 1024 * 1024, 256):
        data.extend(read(address + offset, 256))
        text = data.decode('utf-16-le', errors='replace')
        if '\0\0' in text:
            text = text.split('\0\0', 1)[0]
            break
    else:
        raise ValueError('Environment terminator was not found.')
    env = {}
    for item in text.split('\0'):
        if '=' in item and not item.startswith('='):
            key, value = item.split('=', 1)
            env[key.upper()] = value
    overrides = ['ANTHROPIC_BASE_URL', 'ANTHROPIC_MODEL', 'CLAUDE_CODE_USE_BEDROCK',
                 'CLAUDE_CODE_USE_VERTEX', 'CLAUDE_CODE_USE_FOUNDRY']
    base_url = urlsplit(env.get('ANTHROPIC_BASE_URL', ''))
    base_host = (base_url.hostname or '').casefold()
    official_base = (base_url.scheme == 'https' and base_host == 'api.anthropic.com'
                     and base_url.port in (None, 443) and not base_url.username and not base_url.password)
    proxy_clean = all(env.get(key, '') in ('', state['ProxyUrl'])
                      for key in ('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY'))
    env_scrubbed = (not env.get('CLAUDE_CONFIG_DIR', '')
                    and all(not env.get(key, '') for key in ('HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY')))
    standalone_kind = ''
    approved_preview = ''
    approved_preview_loopback_only = True
    if local_service_verified and proxy_clean:
        argv = read_process_argv(params)
        standalone_kind = standalone_web_server(argv, image.value)
        if not standalone_kind:
            approved_preview, approved_preview_loopback_only = approved_local_preview(params, argv, image.value)
    print(json.dumps({
        'Pid': pid, 'ApprovedPath': approved_path,
        'LocalServiceIdentityVerified': local_service_verified,
        'StandaloneWebServer': standalone_kind,
        'ApprovedLocalPreview': approved_preview,
        'ApprovedLocalPreviewLoopbackOnly': approved_preview_loopback_only,
        'ProxyEnvClean': proxy_clean,
        'EnvironmentScrubbed': env_scrubbed,
        'ConfigDirMatches': env.get('CLAUDE_CONFIG_DIR', '').casefold() == state['ConfigDir'].casefold(),
        'HttpProxyMatches': env.get('HTTP_PROXY') == state['ProxyUrl'],
        'HttpsProxyMatches': env.get('HTTPS_PROXY') == state['ProxyUrl'],
        'AllProxyMatches': env.get('ALL_PROXY') == state['ProxyUrl'],
        'NoProxyOnlyLoopback': set(env.get('NO_PROXY', '').split(',')) == {'localhost', '127.0.0.1', '::1'},
        'ProviderOverrideNames': [key for key in overrides if env.get(key)],
        'BaseUrlHost': base_host,
        'BaseUrlIsOfficialAnthropicApi': official_base,
        'UnexpectedProviderOverrideNames': [key for key in overrides if env.get(key)
                                           and not (key == 'ANTHROPIC_BASE_URL' and official_base)],
        'AutoUpdaterDisabled': env.get('DISABLE_AUTOUPDATER') == '1',
        'TlsVerificationEnabled': env.get('NODE_TLS_REJECT_UNAUTHORIZED') != '0',
        'UnexpectedTlsOverrideNames': [key for key in ['NODE_EXTRA_CA_CERTS', 'SSL_CERT_FILE',
                                     'SSL_CERT_DIR', 'CURL_CA_BUNDLE', 'REQUESTS_CA_BUNDLE'] if env.get(key)],
    }))
finally:
    k.CloseHandle(h)
    watchdog.cancel()
