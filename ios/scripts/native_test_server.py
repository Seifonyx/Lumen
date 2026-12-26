"""Local provider fixture and real Firebase emulator seed for native UI tests. No live accounts."""
import base64
import json
import threading
import time
import urllib.parse
import urllib.request
import urllib.error
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PROJECT = 'demo-lumen-native'
REQUESTS = []


def json_request(url, body, method='POST', owner=False):
    headers = {'Content-Type': 'application/json'}
    if owner:
        headers['Authorization'] = 'Bearer owner'
    request = urllib.request.Request(url, data=json.dumps(body).encode(), headers=headers, method=method)
    return retrying(lambda: json.load(urllib.request.urlopen(request, timeout=20)))


def retrying(call, attempts=4):
    # The local Firestore emulator sometimes stalls for a while on a busy hosted Mac (2026-11-11: seeding
    # timed out in two shards before any test ran). Every write here is idempotent (PATCH, DELETE), so
    # retrying after a pause cannot change the fixture.
    for attempt in range(attempts):
        try:
            return call()
        except (TimeoutError, urllib.error.URLError, ConnectionError):
            if attempt == attempts - 1: raise
            time.sleep(2 * (attempt + 1))


def field(value):
    if isinstance(value, bool): return {'booleanValue': value}
    if isinstance(value, int): return {'integerValue': str(value)}
    if isinstance(value, float): return {'doubleValue': value}
    if isinstance(value, str): return {'stringValue': value}
    if isinstance(value, list): return {'arrayValue': {'values': [field(v) for v in value]}}
    if isinstance(value, dict): return {'mapValue': {'fields': {k: field(v) for k, v in value.items()}}}
    raise ValueError(type(value))


def document(path, data):
    url = f'http://127.0.0.1:18080/v1/projects/{PROJECT}/databases/(default)/documents/{path}'
    return json_request(url, {'fields': {k: field(v) for k, v in data.items()}}, method='PATCH', owner=True)


def seed():
    # Each simulator profile gets a fresh, local-only database.
    assert PROJECT.startswith('demo-')
    reset = urllib.request.Request(f'http://127.0.0.1:18080/emulator/v1/projects/{PROJECT}/databases/(default)/documents', method='DELETE')
    retrying(lambda: urllib.request.urlopen(reset, timeout=20).close())
    def b64(value): return base64.urlsafe_b64encode(json.dumps(value, separators=(',', ':')).encode()).decode().rstrip('=')
    token = b64({'alg': 'none', 'typ': 'JWT'}) + '.' + b64({
        'sub': 'fixture-native-user', 'email': 'seifeldingamal2021@gmail.com', 'email_verified': True,
        'name': 'Native QA', 'iss': 'https://accounts.google.com', 'aud': 'fixture-client'}) + '.'
    result = json_request('http://127.0.0.1:19099/identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=fixture-api-key', {
        'requestUri': 'http://localhost', 'postBody': urllib.parse.urlencode({'id_token': token, 'providerId': 'google.com'}), 'returnSecureToken': True})
    uid = result['localId']
    document(f'modelRouter/{uid}/memory/all', {'items': {'seed-memory': {
        'id': 'seed-memory', 'text': 'Prefers metric units', 'createdAt': 1700000000000, 'updatedAt': 1700000000000, 'source': 'manual'}}})
    document(f'modelRouter/{uid}', {'groqKey': 'fixture-provider-key', 'settings': {'theme': 'dark', 'aboutMe': 'FIXTURE_ABOUT_ME', 'projects': [
        {'id': 'fixture-project', 'name': 'Fixture project', 'instructions': 'PROJECT_FIXTURE_INSTRUCTIONS',
         'color': 'blue', 'createdAt': 1700000000000, 'updatedAt': 1700000000000}]}})
    document(f'modelRouter/{uid}/chats/project-fixture-chat', {
        'title': 'Project fixture chat', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': ['project-user'], 'count': 1, 'model': 'fixture-model', 'rev': 1700000001000,
        'deleted': False, 'projectId': 'fixture-project'})
    document(f'modelRouter/{uid}/chats/project-fixture-chat/messages/project-user', {
        'id': 'project-user', 'role': 'user', 'text': 'A question asked in the web project', 'index': 0,
        'createdAt': 1700000000000, 'status': 'done'})
    document(f'modelRouter/{uid}/chats/web-fixture', {
        'title': 'Web history fixture', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': ['web-user', 'web-assistant'], 'count': 2, 'model': 'fixture-model', 'rev': 1700000001000,
        'deleted': False, 'projectId': 'preserve-project', 'documents': [{'id': 'preserve-document'}], 'customFutureField': 'preserve-me'})
    for index, (mid, role, text) in enumerate([('web-user', 'user', 'Question from the web'), ('web-assistant', 'assistant', 'An existing web reply.')]):
        document(f'modelRouter/{uid}/chats/web-fixture/messages/{mid}', {
            'id': mid, 'role': role, 'text': text, 'index': index, 'createdAt': 1700000000000 + index * 1000,
            'status': 'done', 'sources': [{'title': 'preserve-citation', 'url': 'https://example.com'}]})
    document(f'modelRouter/{uid}/chats/revision-fixture', {
        'title': 'Original revision question', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': ['revision-user', 'revision-assistant'], 'count': 2, 'model': 'fixture-model', 'rev': 1700000001000,
        'deleted': False, 'projectId': 'revision-project'})
    document(f'modelRouter/{uid}/chats/revision-fixture/messages/revision-user', {
        'id': 'revision-user', 'role': 'user', 'text': 'Original revision question', 'index': 0,
        'createdAt': 1700000000000, 'status': 'done', 'futureMessageField': 'preserve-through-revisions',
        'files': [
            {'id': 'revision-file', 'name': 'notes.txt', 'mime': 'text/plain', 'text': 'preserved attachment'},
            {'id': 'unavailable-revision-image', 'name': 'old.jpg', 'mime': 'image/jpeg', 'kind': 'image', 'size': 12, 'stored': True}
        ]})
    document(f'modelRouter/{uid}/files/unavailable-revision-image', {
        'chatId': 'revision-fixture', 'name': 'old.jpg', 'mime': 'image/jpeg', 'data': 'bm90IGFuIGltYWdl'})
    document(f'modelRouter/{uid}/chats/revision-fixture/messages/revision-assistant', {
        'id': 'revision-assistant', 'role': 'assistant', 'text': 'A native streamed reply.', 'index': 1,
        'createdAt': 1700000001000, 'status': 'done'})
    document(f'modelRouter/{uid}/chats/metadata-fixture', {
        'title': 'History management fixture', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': ['metadata-user'], 'count': 1, 'model': 'fixture-model', 'rev': 1700000001000,
        'deleted': False, 'projectId': 'preserve-metadata-project', 'customFutureField': 'preserve-metadata-field'})
    document(f'modelRouter/{uid}/chats/metadata-fixture/messages/metadata-user', {
        'id': 'metadata-user', 'role': 'user', 'text': 'Recovery notes from last winter', 'index': 0,
        'createdAt': 1700000000000, 'status': 'done'})
    long_ids = [f'long-{i}' for i in range(180)]
    document(f'modelRouter/{uid}/chats/long-fixture', {
        'title': 'Long conversation fixture', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': long_ids, 'count': len(long_ids), 'model': 'fixture-model', 'rev': 1700000001000,
        'deleted': False, 'customFutureField': 'preserve-long-history'})
    for index, mid in enumerate(long_ids):
        document(f'modelRouter/{uid}/chats/long-fixture/messages/{mid}', {
            'id': mid, 'role': 'user' if index % 2 == 0 else 'assistant', 'text': f'Long history message {index}',
            'index': index, 'createdAt': 1700000000000 + index, 'status': 'done'})
    document(f'modelRouter/{uid}/chats/delete-fixture/nativeMetadataOps/old-operation', {'appliedAt': 1700000000000})
    document(f'modelRouter/{uid}/chats/delete-fixture', {
        'title': 'Delete fixture chat', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': ['private-message'], 'count': 1, 'rev': 1700000001000, 'deleted': False})
    shared_file = {'id': 'delete-original', 'name': 'private.txt', 'mime': 'text/plain', 'kind': 'text',
                   'size': 7, 'text': 'private', 'stored': True}
    document(f'modelRouter/{uid}/chats/delete-fixture/messages/private-message', {
        'id': 'private-message', 'role': 'user', 'text': 'Private deletion fixture', 'index': 0,
        'createdAt': 1700000000000, 'files': [shared_file]})
    document(f'modelRouter/{uid}/files/delete-original', {
        'chatId': 'delete-fixture', 'name': 'private.txt', 'mime': 'text/plain', 'data': 'cHJpdmF0ZQ=='})
    document(f'modelRouter/{uid}/chats/shared-original-fixture', {
        'title': 'Shared attachment fixture', 'createdAt': 1700000000000, 'updatedAt': 1700000001000,
        'ids': ['shared-message'], 'count': 1, 'rev': 1700000001000, 'deleted': False})
    document(f'modelRouter/{uid}/chats/shared-original-fixture/messages/shared-message', {
        'id': 'shared-message', 'role': 'user', 'text': 'Keep this attachment', 'index': 0,
        'createdAt': 1700000000000, 'files': [shared_file]})
    return uid


UPDATE_VERSION = '99.0.0'
UPDATE_PREFIX = '/v1/lumen-update/'


def update_ipa():
    """A small stand-in Lumen IPA at UPDATE_VERSION: the app's own self-update installs it in the simulator, over a
    stand-in LiveContainer app folder (AppUpdater.integration)."""
    import hashlib, io, plistlib, zipfile
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, 'w', zipfile.ZIP_DEFLATED) as archive:
        archive.writestr('Payload/Lumen.app/Info.plist', plistlib.dumps({
            'CFBundleIdentifier': 'io.github.seifonyx.lumen', 'CFBundleExecutable': 'Lumen',
            'CFBundleShortVersionString': UPDATE_VERSION, 'CFBundleVersion': '1'}, fmt=plistlib.FMT_BINARY))
        executable = zipfile.ZipInfo('Payload/Lumen.app/Lumen', date_time=(2026, 1, 1, 0, 0, 0))
        executable.external_attr = 0o100755 << 16
        executable.compress_type = zipfile.ZIP_DEFLATED
        archive.writestr(executable, b'\xcf\xfa\xed\xfe' + b'fixture executable ' * 8192)
        archive.writestr('Payload/Lumen.app/Frameworks/Fixture.framework/Fixture', b'fixture framework ' * 1024)
    data = buffer.getvalue()
    return data, hashlib.sha256(data).hexdigest()


UPDATE_IPA, UPDATE_SHA256 = update_ipa()


def update_feed():
    base = 'http://127.0.0.1:18081' + UPDATE_PREFIX
    return {'name': 'Lumen Native (fixture)', 'apps': [{
        'name': 'Lumen', 'bundleIdentifier': 'io.github.seifonyx.lumen', 'versions': [
            {'version': UPDATE_VERSION, 'date': '2026-12-18', 'downloadURL': base + 'Lumen.ipa', 'size': len(UPDATE_IPA),
             'sha256': UPDATE_SHA256, 'minOSVersion': '26.0',
             'localizedDescription': 'Updates install from inside Lumen.\n\n• FIXTURE_UPDATE_NOTE'},
            {'version': '98.0.0', 'date': '2026-12-01', 'downloadURL': base + 'missing.ipa', 'size': 1,
             'minOSVersion': '26.0', 'localizedDescription': 'An earlier fixture update.'},
        ]}]}


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def response(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def authorized(self): return self.headers.get('Authorization') == 'Bearer fixture-provider-key'
    def do_GET(self):
        if self.path == UPDATE_PREFIX + 'feed.json': return self.response(200, update_feed())
        if self.path == UPDATE_PREFIX + 'Lumen.ipa':
            self.send_response(200)
            self.send_header('Content-Type', 'application/octet-stream')
            self.send_header('Content-Length', str(len(UPDATE_IPA)))
            self.end_headers()
            self.wfile.write(UPDATE_IPA)
            return
        if self.path.startswith(UPDATE_PREFIX): return self.response(404, {'error': 'no such fixture file'})
        if not self.authorized(): return self.response(401, {'error': 'fixture rejected'})
        return self.response(200, {'data': [{'id': 'fixture-model', 'active': True}, {'id': 'meta-llama/llama-4-scout-17b-16e-instruct', 'active': True}]})
    def do_POST(self):
        if not self.authorized(): return self.response(401, {'error': 'fixture rejected'})
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        REQUESTS.append(body)
        prompt = body.get('messages', [{}])[-1].get('content', '')
        if isinstance(prompt, list): prompt = ' '.join(str(p.get('text', '')) for p in prompt)
        if 'Fail this request' in prompt: return self.response(503, {'error': 'provider fixture failure'})
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        tokens = ['A native ', 'streamed ', 'reply.'] if 'Stop' not in prompt else ['Partial reply. '] * 30
        # Long enough that a slow simulator has left Lumen well before the reply ends.
        if 'Stop by' in prompt: tokens = tokens * 2
        if 'REMEMBER_THIS_FIXTURE' in prompt:
            # A reply that saves a memory, its hidden line split across tokens as a real stream would.
            tokens = ['Noted', ' for later.', '\n[[reme', 'mber: Likes fixture ', 'tests]]']
        if 'RICH_FIXTURE' in prompt:
            # Everything a reply can show besides words: a formula, coloured code, a diagram and a page.
            tokens = ['The area is $\\pi r^2$.\n\n', '$$\\frac{a}{b} = \\sqrt{2}$$\n\n', '```swift\nlet a = 1 // one\n```\n\n',
                      '```mermaid\nflowchart TD\nA[Fixture start (one)] --> B{Works?}\n```\n\n',
                      '```html\n<!doctype html><html><head><title>Fixture page</title></head><body><h1>Fixture heading</h1>',
                      '<button onclick="this.textContent=\'Pressed\'">Press me</button></body></html>\n```\n\nThat is all.']
        try:
            if 'THINK_FIXTURE' in prompt:
                # A thinking model: its reasoning arrives first, apart from the answer.
                for thought in ['Weighing ', 'the fixture ', 'question.']:
                    time.sleep(0.25)
                    event = json.dumps({'choices': [{'delta': {'reasoning_content': thought}}]})
                    self.wfile.write(('data: ' + event + '\r\n\r\n').encode())
                    self.wfile.flush()
            for token in tokens:
                time.sleep(0.25)
                event = json.dumps({'choices': [{'delta': {'content': token}}]})
                self.wfile.write(('data: ' + event + '\r\n\r\n').encode())
                self.wfile.flush()
            self.wfile.write(b'data: [DONE]\n\n')
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError): pass


def start():
    server = ThreadingHTTPServer(('127.0.0.1', 18081), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def verify_roundtrip(shard='all'):
    """Independently validate each isolated UI shard against the real Firestore emulator.

    Both groups run on each iPhone size; no combined checks can pass using stale data
    from another runner. 'all' retains the original developer full-suite behavior.
    """
    if shard not in {'sync', 'features', 'all'}:
        raise ValueError(f'Unknown UI verification shard: {shard}')
    account = seed_user_id()
    url = f'http://127.0.0.1:18080/v1/projects/{PROJECT}/databases/(default)/documents/modelRouter/{account}/chats/web-fixture'
    deleted_url = url.removesuffix('web-fixture') + 'delete-fixture'
    chats_url = url.removesuffix('web-fixture')
    request = urllib.request.Request(chats_url.rstrip('/'), headers={'Authorization': 'Bearer owner'})
    with urllib.request.urlopen(request, timeout=15) as response:
        all_chats = json.load(response).get('documents', [])
    checks = {}
    if shard in {'sync', 'all'}:
        request = urllib.request.Request(url, headers={'Authorization': 'Bearer owner'})
        with urllib.request.urlopen(request, timeout=15) as response:
            fields = json.load(response)['fields']
        assert fields['projectId']['stringValue'] == 'preserve-project'
        assert fields['customFutureField']['stringValue'] == 'preserve-me'
        assert fields['documents']['arrayValue']['values'][0]['mapValue']['fields']['id']['stringValue'] == 'preserve-document'
        ids = [v['stringValue'] for v in fields['ids']['arrayValue']['values']]
        assert ids[:2] == ['web-user', 'web-assistant'], ids
        assert len(ids) >= 4, 'Native follow-up was not synced to the web chat'
        old_message = urllib.request.Request(url + '/messages/web-assistant', headers={'Authorization': 'Bearer owner'})
        with urllib.request.urlopen(old_message, timeout=15) as response:
            old_fields = json.load(response)['fields']
        assert old_fields['sources']['arrayValue']['values'][0]['mapValue']['fields']['title']['stringValue'] == 'preserve-citation'
        assert any(r.get('model') == 'fixture-model' and any(m.get('content') == 'An existing web reply.' for m in r.get('messages', [])) for r in REQUESTS), 'Provider did not receive reopened web context'
        attachment_requests = [r for r in REQUESTS if 'NATIVE_ATTACHMENT_FILE_CONTENT' in json.dumps(r)]
        assert attachment_requests, 'Attachment text never reached provider'
        assert any('data:image/jpeg;base64,' in json.dumps(r) for r in attachment_requests), 'Actual image bytes never reached vision provider'
        attachment_chat = next(d for d in all_chats if d['fields'].get('title', {}).get('stringValue') == 'Review these native attachments')
        attachment_url = chats_url + attachment_chat['name'].rsplit('/', 1)[-1] + '/messages'
        with urllib.request.urlopen(urllib.request.Request(attachment_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            saved = json.load(response)['documents']
        user = next(d['fields'] for d in saved if d['fields']['role']['stringValue'] == 'user')
        files = user['files']['arrayValue']['values']
        assert len(files) == 2
        for entry in files:
            file = entry['mapValue']['fields']
            assert 'data' not in file, 'Original bytes duplicated in message document'
            original = url.split('/chats/')[0] + '/files/' + file['id']['stringValue']
            with urllib.request.urlopen(urllib.request.Request(original, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
                data = base64.b64decode(json.load(response)['fields']['data']['stringValue'])
            assert data, 'Attachment original missing'
        long_requests = [r for r in REQUESTS if any(m.get('content') == 'NATIVE_LONG_FOLLOWUP' for m in r.get('messages', []))]
        assert long_requests and all(len([m for m in r['messages'] if m.get('role') != 'system']) <= 40 for r in long_requests), 'Long context is not bounded'
        assert any(m.get('content') == 'Long history message 179' for m in long_requests[-1]['messages']), 'Newest history missing from reply context'
        assert all(m.get('content') != 'Long history message 0' for m in long_requests[-1]['messages']), 'Oldest history was sent beyond context budget'
        with urllib.request.urlopen(urllib.request.Request(chats_url + 'long-fixture', headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            long_chat = json.load(response)['fields']
        assert long_chat['customFutureField']['stringValue'] == 'preserve-long-history'
        long_ids = [v['stringValue'] for v in long_chat['ids']['arrayValue']['values']]
        assert long_ids[:180] == [f'long-{i}' for i in range(180)] and len(long_ids) >= 182, 'Long history was truncated in storage'
        metadata_url = chats_url + 'metadata-fixture'
        with urllib.request.urlopen(urllib.request.Request(metadata_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            managed = json.load(response)['fields']
        assert managed['title']['stringValue'] == 'Renamed training chat'
        assert managed['pinned']['booleanValue'] is True and managed['archived']['booleanValue'] is False
        assert managed['projectId']['stringValue'] == 'preserve-metadata-project'
        assert managed['customFutureField']['stringValue'] == 'preserve-metadata-field'
        assert [v['stringValue'] for v in managed['ids']['arrayValue']['values']] == ['metadata-user']
        # Projects: the web project and its instructions reached the provider, the native chat was created in
        # it, and a project created on the iPhone was added to the web's settings with everything else kept.
        account_url = url.split('/chats/')[0]
        with urllib.request.urlopen(urllib.request.Request(account_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            settings = json.load(response)['fields']['settings']['mapValue']['fields']
        assert settings['theme']['stringValue'] == 'dark', 'Saving a project lost other settings'
        projects = [p['mapValue']['fields'] for p in settings['projects']['arrayValue']['values']]
        names = [p['name']['stringValue'] for p in projects]
        assert names[0] == 'Fixture project' and 'Native project' in names, names
        assert projects[0]['color']['stringValue'] == 'blue', 'Saving a project lost a web project field'
        project_requests = [r for r in REQUESTS if any(m.get('content') == 'NATIVE_PROJECT_QUESTION' for m in r.get('messages', []))]
        assert project_requests, 'The project question never reached the provider'
        assert any(m.get('role') == 'system' and 'PROJECT_FIXTURE_INSTRUCTIONS' in str(m.get('content')) for m in project_requests[-1]['messages']), \
            'Project instructions were not sent'
        project_chat = next(d for d in all_chats if d['fields'].get('title', {}).get('stringValue') == 'NATIVE_PROJECT_QUESTION')
        assert project_chat['fields']['projectId']['stringValue'] == 'fixture-project', 'The new chat was not created in its project'
        checks['projectsRoundtrip'] = True
        # Voice and Siri: the dictated message and Ask Lumen's question were sent; a lumen:// link only filled in
        # the message and never sent it.
        def sent(text):
            return any(any(m.get('content') == text for m in r.get('messages', [])) for r in REQUESTS)
        assert sent('Dictated fixture question'), 'The dictated message was never sent'
        assert sent('Asked by Siri'), 'Ask Lumen never sent its question'
        assert not any('From a link' in str(m.get('content')) for r in REQUESTS for m in r.get('messages', [])), 'A link sent a message'
        checks['voiceAndShortcutsSent'] = True
        checks.update({'firebaseSDKRoundtrip': True, 'unknownMetadataPreserved': True,
                       'existingMessageFieldsPreserved': True, 'webOrderingPreserved': True,
                       'attachmentRoundtrip': True, 'longHistoryPreserved': True,
                       'metadataRoundtrip': True})
    if shard in {'features', 'all'}:
        with urllib.request.urlopen(urllib.request.Request(deleted_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            deleted = json.load(response)['fields']
        assert deleted['deleted']['booleanValue'] is True
        assert 'title' not in deleted and 'ids' not in deleted, 'Deletion retained private chat metadata'
        with urllib.request.urlopen(urllib.request.Request(deleted_url + '/messages', headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            assert not json.load(response).get('documents'), 'Deleted message documents remain'
        shared_url = url.removesuffix('web-fixture') + 'shared-original-fixture/messages/shared-message'
        with urllib.request.urlopen(urllib.request.Request(shared_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            shared_fields = json.load(response)['fields']
        original_id = shared_fields['files']['arrayValue']['values'][0]['mapValue']['fields']['id']['stringValue']
        assert original_id == 'delete-original', 'Surviving chat lost its attachment reference'
        original_url = url.split('/chats/')[0] + '/files/' + original_id
        with urllib.request.urlopen(urllib.request.Request(original_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            original = json.load(response)['fields']
        assert original['data']['stringValue'] == 'cHJpdmF0ZQ==', 'Surviving chat lost the shared original'
        assert any(any(m.get('content') == 'LUMEN_TEMPORARY_SECRET' for m in r.get('messages', [])) for r in REQUESTS), 'Temporary journey never reached provider'
        assert 'LUMEN_TEMPORARY_SECRET' not in json.dumps(all_chats), 'Temporary metadata leaked to cloud'
        for chat in all_chats:
            chat_id = chat['name'].rsplit('/', 1)[-1]
            with urllib.request.urlopen(urllib.request.Request(chats_url + chat_id + '/messages', headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
                assert 'LUMEN_TEMPORARY_SECRET' not in response.read().decode(), 'Temporary messages leaked to cloud'
        original_chat = next(d for d in all_chats if d['fields'].get('title', {}).get('stringValue') == 'Original revision question')
        root_id = original_chat['name'].rsplit('/', 1)[-1]
        branches = [d for d in all_chats if d['fields'].get('nativeRoot', {}).get('stringValue') == root_id]
        for branch in branches:
            assert branch['fields']['projectId']['stringValue'] == 'revision-project'
            branch_ids = [v['stringValue'] for v in branch['fields']['ids']['arrayValue']['values']]
            message_url = chats_url + branch['name'].rsplit('/', 1)[-1] + '/messages/' + branch_ids[0]
            with urllib.request.urlopen(urllib.request.Request(message_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
                message_fields = json.load(response)['fields']
            attachments = [value['mapValue']['fields'] for value in message_fields['files']['arrayValue']['values']]
            assert attachments[0]['text']['stringValue'] == 'preserved attachment'
            assert attachments[1]['id']['stringValue'] == 'unavailable-revision-image', 'Revision discarded the historical image reference'
            assert message_fields['futureMessageField']['stringValue'] == 'preserve-through-revisions'
        assert len(branches) >= 2, 'Edited and regenerated versions were not synced'
        original_ids = [v['stringValue'] for v in original_chat['fields']['ids']['arrayValue']['values']]
        assert len(original_ids) == 2, 'Revision changed the original conversation'
        original_message_url = chats_url + root_id + '/messages/' + original_ids[0]
        with urllib.request.urlopen(urllib.request.Request(original_message_url, headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            assert json.load(response)['fields']['text']['stringValue'] == 'Original revision question'
        assert any(any(isinstance(m.get('content'), str) and m['content'].startswith('Edited revision question') for m in r.get('messages', [])) for r in REQUESTS), 'Provider never received the edited prompt'
        with urllib.request.urlopen(urllib.request.Request(deleted_url + '/nativeMetadataOps', headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            assert not json.load(response).get('documents'), 'Deleted metadata operation markers remain'
        # Auto: the question reached the provider, and its reply was saved with the model and Auto's reason, in the
        # web's per-message fields.
        assert any(any(m.get('content') == 'NATIVE_AUTO_QUESTION' for m in r.get('messages', [])) for r in REQUESTS),             'Auto never sent the question; user messages seen: ' + repr([m.get('content') for r in REQUESTS for m in r.get('messages', []) if m.get('role') == 'user'][-12:])
        auto_chat = next(d for d in all_chats if d['fields'].get('title', {}).get('stringValue') == 'NATIVE_AUTO_QUESTION')
        auto_ids = [v['stringValue'] for v in auto_chat['fields']['ids']['arrayValue']['values']]
        with urllib.request.urlopen(urllib.request.Request(chats_url + auto_chat['name'].rsplit('/', 1)[-1] + '/messages/' + auto_ids[-1],
                                                           headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            auto_reply = json.load(response)['fields']
        # Auto picks by measured speed, so either of the fixture's models may answer; the reply must name one.
        assert auto_reply.get('model', {}).get('stringValue') in ('fixture-model', 'meta-llama/llama-4-scout-17b-16e-instruct'), \
            'Auto reply lost its model: ' + repr(auto_reply.get('model'))
        assert auto_reply['route']['stringValue'], 'Auto reply lost its reason'
        # A layout goes in its own order: the question went first to the layout's first model.
        layout_requests = [r for r in REQUESTS if any(m.get('content') == 'NATIVE_LAYOUT_QUESTION' for m in r.get('messages', []))]
        assert layout_requests and layout_requests[0].get('model') == 'fixture-model', \
            'The layout did not start with its first model: ' + repr([r.get('model') for r in layout_requests])
        checks['autoRouteRecorded'] = True
        # Memory: the request carried the saved memory and About you, and the reply's hidden line became a memory
        # in the web's document, next to the one already there.
        memory_requests = [r for r in REQUESTS if any('REMEMBER_THIS_FIXTURE' in str(m.get('content')) for m in r.get('messages', []))]
        assert memory_requests, 'The memory question never reached the provider'
        lead = memory_requests[-1]['messages'][0]
        assert lead.get('role') == 'system' and 'Prefers metric units' in lead.get('content', '') and 'FIXTURE_ABOUT_ME' in lead.get('content', ''), \
            'Memory and About you were not sent'
        with urllib.request.urlopen(urllib.request.Request(url.split('/chats/')[0] + '/memory/all', headers={'Authorization': 'Bearer owner'}), timeout=15) as response:
            saved = [v['mapValue']['fields'] for v in json.load(response)['fields']['items']['mapValue']['fields'].values()]
        texts = [m['text']['stringValue'] for m in saved]
        assert 'Likes fixture tests' in texts and 'Prefers metric units' in texts, texts
        assert next(m for m in saved if m['text']['stringValue'] == 'Likes fixture tests')['source']['stringValue'] == 'chat'
        checks['memoryRoundtrip'] = True
        checks.update({'deletedContentCleaned': True, 'revisionVersionsPreserved': True,
                       'temporaryContentAbsent': True})
    checks['providerRequests'] = len(REQUESTS)
    return checks


def seed_user_id():
    request = urllib.request.Request(f'http://127.0.0.1:19099/identitytoolkit.googleapis.com/v1/projects/{PROJECT}/accounts:query',
                                     data=b'{}', headers={'Authorization': 'Bearer owner', 'Content-Type': 'application/json'}, method='POST')
    with urllib.request.urlopen(request, timeout=15) as response:
        users = json.load(response)['userInfo']
    return next(u['localId'] for u in users if u.get('email') == 'seifeldingamal2021@gmail.com')
