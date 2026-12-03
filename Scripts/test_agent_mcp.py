#!/usr/bin/env python3
"""Integration test for the `taskfold-mcp` helper (Phase 11.6).

Usage: Scripts/test_agent_mcp.py --app <isolated Debug Taskfold.app>

The app must be an isolated probe (a bundle other than com.dbakp.taskfold.mac, built from Scripts/prepare_isolated_mac_ui.py).
For each scenario the test launches its own probe with fixture data (`--preview --agents-fixture`) and drives the helper
embedded in that probe over stdio, as an MCP client would. The helper finds its socket from the probe's bundle identifier,
so it can never reach the everyday Taskfold. Probes are stopped by their own PID. The test never sends input to any window.
"""
import argparse, json, os, pathlib, plistlib, queue, shutil, signal, socket, subprocess, sys, tempfile, threading, time, unittest
from datetime import date, timedelta

APP = None
EVERYDAY = 'com.dbakp.taskfold.mac'
CODE = '7Q4-K2M'

def bundle_id(app): return plistlib.loads((app / 'Contents/Info.plist').read_bytes())['CFBundleIdentifier']
def executable(app): return app / 'Contents/MacOS' / plistlib.loads((app / 'Contents/Info.plist').read_bytes())['CFBundleExecutable']
def home(): return pathlib.Path.home()
def candidates(bid):
    return [home() / 'Library/Containers' / bid / 'Data/tmp/agent.sock', home() / 'Library/Application Support/Taskfold' / f'agent-{bid}.sock']

class Probe:
    """One isolated app instance with fixture data. Never the everyday app."""
    def __init__(self, *flags, name='probe'):
        assert bundle_id(APP) != EVERYDAY, 'refusing to use the everyday bundle'
        self.bid = bundle_id(APP)
        self.flags = ['--preview', '--agents-fixture', *flags]
        self.pid = None
    def start(self):
        binary = str(executable(APP).resolve())
        before = self._pids(binary)
        assert not before, f'a probe of this bundle is already running: {before}'
        subprocess.run(['open', '-n', '-g', '-j', str(APP), '--args', *self.flags], check=True)
        deadline = time.time() + 40
        while time.time() < deadline and self.pid is None:
            found = self._pids(binary)
            if found: self.pid = found[0]
            time.sleep(0.2)
        assert self.pid, 'the probe did not start'
        while time.time() < deadline:
            # A socket file can outlive a stopped probe, so only a socket that accepts a connection counts.
            for path in candidates(self.bid):
                try: raw_exchange(path)
                except OSError: continue
                return self
            time.sleep(0.2)
        raise AssertionError('the probe never opened its socket')
    @staticmethod
    def _pids(binary):
        out = subprocess.run(['pgrep', '-f', '-x', binary + '.*'], capture_output=True, text=True).stdout.split()
        return [int(p) for p in out]
    def stop(self):
        if self.pid:
            try: os.kill(self.pid, signal.SIGTERM)
            except ProcessLookupError: pass
            for _ in range(50):
                try: os.kill(self.pid, 0)
                except ProcessLookupError: break
                time.sleep(0.1)
        self.pid = None
    def socket_path(self):
        for path in candidates(self.bid):
            try: raw_exchange(path)
            except OSError: continue
            return path
        raise AssertionError('no live socket')
    def activity(self):
        """The connections and activity log, read over the socket (fixture probes only)."""
        return raw_exchange(self.socket_path(), {'op': 'fixture_state'})[0]['state']

class Helper:
    """An MCP client driving `taskfold-mcp` over stdio."""
    def __init__(self, code=CODE, state_dir=None, helper=None, extra_env=None):
        self.state_dir = state_dir or tempfile.mkdtemp(prefix='tf-mcp-state-')
        env = dict(os.environ, TASKFOLD_MCP_STATE_DIR=self.state_dir, TASKFOLD_MCP_NO_LAUNCH='1', **(extra_env or {}))
        self.proc = subprocess.Popen([str(helper or APP / 'Contents/MacOS/taskfold-mcp'), '--connection', code], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, env=env, text=True, bufsize=1)
        self.lines = queue.Queue(); self.next_id = 0
        threading.Thread(target=self._pump, daemon=True).start()
    def _pump(self):
        for line in self.proc.stdout: self.lines.put(line)
    def send(self, obj): self.proc.stdin.write(json.dumps(obj) + '\n'); self.proc.stdin.flush()
    def request(self, method, params=None, timeout=30):
        self.next_id += 1
        self.send({'jsonrpc': '2.0', 'id': self.next_id, 'method': method, 'params': params or {}})
        reply = json.loads(self.lines.get(timeout=timeout))
        assert reply['id'] == self.next_id, reply
        return reply
    def handshake(self, name='Claude Desktop'):
        reply = self.request('initialize', {'protocolVersion': '2025-06-18', 'capabilities': {}, 'clientInfo': {'name': name, 'version': '1.0'}})
        self.send({'jsonrpc': '2.0', 'method': 'notifications/initialized'})
        return reply
    def call(self, tool, **arguments):
        """Returns (isError, text)."""
        result = self.request('tools/call', {'name': tool, 'arguments': arguments})['result']
        return result['isError'], result['content'][0]['text']
    def data(self, tool, **arguments):
        error, text = self.call(tool, **arguments)
        assert not error, text
        return json.loads(text)
    def close(self):
        try: self.proc.stdin.close()
        except Exception: pass
        try: self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired: self.proc.kill()
    def secret_file(self):
        files = list(pathlib.Path(self.state_dir).glob('*.secret'))
        return files[0] if files else None

def raw_exchange(path, *objects):
    """Talk to the socket directly, as a process that is not the helper."""
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); client.settimeout(15); client.connect(str(path))
    replies = []; buffer = b''
    for obj in objects:
        client.sendall((obj if isinstance(obj, str) else json.dumps(obj)).encode() + b'\n')
        while b'\n' not in buffer: buffer += client.recv(65536)
        line, buffer = buffer.split(b'\n', 1); replies.append(json.loads(line))
    client.close()
    return replies

class MainScenario(unittest.TestCase):
    """Pairing allowed, bulk allowed: the happy path, scopes, limits and the tools."""
    @classmethod
    def setUpClass(cls):
        cls.probe = Probe('--agents-pairing=allow', '--agents-bulk=allow', '--schedule-fixture', '--schedule-closed', name='main').start()
        cls.helper = Helper()
    @classmethod
    def tearDownClass(cls):
        cls.helper.close(); cls.probe.stop()

    def test_01_handshake_and_tool_list(self):
        reply = self.helper.handshake('Claude Desktop')
        self.assertEqual(reply['result']['protocolVersion'], '2025-06-18')
        self.assertEqual(reply['result']['serverInfo']['name'], 'taskfold')
        names = [tool['name'] for tool in self.helper.request('tools/list')['result']['tools']]
        self.assertEqual(names, ['list_tasks', 'get_task', 'list_projects', 'add_tasks', 'get_day', 'propose_schedule'])
        self.assertEqual(self.helper.request('ping')['result'], {})

    def test_02_first_call_pairs_and_issues_a_secret(self):
        self.assertIsNone(self.helper.secret_file())
        listing = self.helper.data('list_tasks', view='all')
        self.assertGreater(listing['count'], 0)
        secret = self.helper.secret_file()
        self.assertIsNotNone(secret); self.assertEqual(oct(secret.stat().st_mode & 0o777), '0o600')
        self.assertGreaterEqual(len(secret.read_text().strip()), 40)
        self.assertEqual(oct(self.probe.socket_path().stat().st_mode & 0o777), '0o600')
        self.assertNotIn('notes', json.dumps(listing))   # notes are off by default
        state = self.probe.activity(); connection = state['connections'][0]
        self.assertEqual((connection['id'], connection['displayName'], connection['kind']), (CODE, 'Claude Desktop', 'claudeDesktop'))
        self.assertEqual(sorted(connection['scopes']), ['tasks:create', 'tasks:read'])   # Read + Add by default, never Delete
        self.assertEqual((connection['includeShared'], connection['includeNotes'], connection['paused']), (False, False, False))
        self.assertTrue(state['settings']['mainSwitch'])

    def test_03_projects_and_reads(self):
        projects = self.helper.data('list_projects')['projects']
        self.assertEqual(projects[0], {'id': 'inbox', 'name': 'Inbox', 'shared': False})
        task = self.helper.data('list_tasks', view='all', limit=3)['tasks'][0]
        self.assertEqual(self.helper.data('get_task', id=task['id'])['task']['title'], task['title'])
        error, text = self.helper.call('get_task', id='does-not-exist')
        self.assertTrue(error); self.assertIn('No task', text)
        error, text = self.helper.call('list_tasks', project='No such project')
        self.assertTrue(error); self.assertIn('No project', text)
        error, text = self.helper.call('list_tasks', view='bogus')
        self.assertTrue(error)

    def test_04_add_tasks_goes_through_quick_add_and_appears(self):
        result = self.helper.data('add_tasks', tasks=['Call the plumber tomorrow 9am p1'])
        self.assertEqual(result['failed'], [])
        added = result['added'][0]
        self.assertEqual(added['title'], 'Call the plumber')
        self.assertEqual(added['priority'], 1)
        tomorrow = (date.today() + timedelta(days=1)).isoformat()
        self.assertEqual(added['due_date'], tomorrow)
        self.assertIn(tomorrow + 'T09:00:00', added['start'])
        self.assertEqual(added['project'], 'Inbox')
        found = self.helper.data('list_tasks', view='all', query='plumber')
        self.assertIn(added['id'], [task['id'] for task in found['tasks']])
        entries = self.probe.activity()['log']['entries']
        adds = [e for e in entries if e['kind'] == 'added']
        self.assertEqual(len(adds), 1); self.assertEqual(adds[0]['taskTitle'], 'Call the plumber'); self.assertEqual(adds[0]['connectionName'], 'Claude')
        self.assertTrue(any(e['kind'] == 'read' and e.get('summary', '').startswith('Read ') for e in entries))

    def test_05_project_text_in_a_line_cannot_choose_the_project(self):
        project = next(p for p in self.helper.data('list_projects')['projects'] if p['id'] != 'inbox')
        result = self.helper.data('add_tasks', tasks=[f"Sneaky #{project['name']}"])
        self.assertEqual(result['added'][0]['project'], 'Inbox')
        into = self.helper.data('add_tasks', tasks=['Filed on purpose'], project=project['name'])
        self.assertEqual(into['added'][0]['project'], project['name'])

    def test_06_add_limits(self):
        error, text = self.helper.call('add_tasks', tasks=[f'Too many {i}' for i in range(26)])
        self.assertTrue(error); self.assertIn('at most 25', text)
        error, text = self.helper.call('add_tasks', tasks=[])
        self.assertTrue(error); self.assertIn('Nothing to add', text)
        error, text = self.helper.call('add_tasks', tasks='not a list')
        self.assertTrue(error)

    def test_07_day_and_proposal_never_change_tasks_or_leak_meeting_titles(self):
        before = self.helper.data('list_tasks', view='all', limit=200)
        day = self.helper.data('get_day')
        self.assertEqual(day['date'], date.today().isoformat())
        self.assertEqual(set(day['capacity']), {'planned_minutes', 'free_minutes', 'working_minutes', 'busy_minutes', 'over_minutes', 'unestimated_tasks', 'task_count'})
        self.assertEqual(len(day['busy']), 3)
        for block in day['busy']: self.assertEqual(set(block), {'start', 'end'})
        proposal = self.helper.data('propose_schedule')
        self.assertIs(proposal['applied'], False); self.assertEqual(proposal['state'], 'proposal')
        self.assertGreater(len(proposal['blocks']), 0)
        everything = json.dumps([day, proposal])
        for title in ('Design sync', 'Lunch with Maya', '1:1 with Jonas'): self.assertNotIn(title, everything)
        self.assertEqual(self.helper.data('list_tasks', view='all', limit=200), before)
        error, text = self.helper.call('get_day', date='tomorrowish')
        self.assertTrue(error)

    def test_08_a_later_connect_presents_the_secret_without_asking_again(self):
        secret = self.helper.secret_file().read_text()
        second = Helper(state_dir=self.helper.state_dir)
        try:
            second.handshake()
            self.assertGreater(second.data('list_tasks', view='inbox')['total'], -1)
            self.assertEqual(self.helper.secret_file().read_text(), secret)   # no new pairing, so no new secret
        finally: second.close()

    def test_09_a_wrong_secret_is_refused(self):
        state = tempfile.mkdtemp(prefix='tf-mcp-state-')
        (pathlib.Path(state) / f'{self.probe.bid}.{CODE}.secret').write_text('not-the-secret')
        wrong = Helper(state_dir=state)
        try:
            wrong.handshake()
            error, text = wrong.call('list_tasks')
            self.assertTrue(error); self.assertIn('couldn’t verify', text)
        finally: wrong.close()

    def test_10_raw_socket_requests_before_pairing_or_with_garbage_are_refused(self):
        path = self.probe.socket_path()
        replies = raw_exchange(path, {'op': 'call', 'tool': 'list_tasks', 'arguments': {}}, 'not json', {'op': 'hello', 'code': 'nope', 'client': 'x'},
                               {'op': 'hello', 'code': '234-567', 'secret': 'guess', 'client': 'x'}, {'op': 'explode'})
        self.assertEqual([r.get('reason') for r in replies], ['not_paired', 'invalid', 'bad_code', 'bad_secret', 'invalid'])
        self.assertTrue(all(r['ok'] is False for r in replies))

    def test_11_helper_refuses_a_malformed_code(self):
        helper = Helper(code='12-34')
        try:
            self.assertEqual(helper.proc.wait(timeout=10), 2)
            self.assertIn('--connection', helper.proc.stderr.read())
        finally: helper.close()

    def test_12_rate_limit_is_last(self):
        for batch in range(2):
            self.assertEqual(len(self.helper.data('add_tasks', tasks=[f'Rate {batch}-{i}' for i in range(25)])['added']), 25)
        error, text = self.helper.call('add_tasks', tasks=[f'Rate over {i}' for i in range(25)])
        self.assertTrue(error); self.assertIn('Too many changes', text)
        # Reads are not writes: still allowed while writes are limited.
        self.assertFalse(self.helper.call('list_projects')[0])

class BulkDeclined(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.probe = Probe('--agents-pairing=allow', '--agents-bulk=deny', name='bulk').start(); cls.helper = Helper(); cls.helper.handshake()
    @classmethod
    def tearDownClass(cls): cls.helper.close(); cls.probe.stop()

    def test_more_than_ten_waits_for_the_user_and_declining_changes_nothing(self):
        error, text = self.helper.call('add_tasks', tasks=[f'Bulk {i}' for i in range(12)])
        self.assertTrue(error); self.assertIn('declined', text)
        self.assertEqual(self.helper.data('list_tasks', view='all', query='Bulk')['total'], 0)
        self.assertEqual(len(self.helper.data('add_tasks', tasks=[f'Small {i}' for i in range(10)])['added']), 10)   # exactly ten does not ask

class PairingRefused(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.probe = Probe('--agents-pairing=deny', '--agents-require-registered-codes', '--agents-pending-code=HJK-MNP', name='deny').start()
    @classmethod
    def tearDownClass(cls): cls.probe.stop()

    def test_an_unknown_code_is_refused_without_a_prompt_and_a_declined_one_is_refused(self):
        unknown = Helper(code=CODE); unknown.handshake()
        try:
            error, text = unknown.call('list_tasks')
            self.assertTrue(error); self.assertIn('doesn’t know', text)
            self.assertIsNone(unknown.secret_file())
        finally: unknown.close()
        pending = Helper(code='HJK-MNP'); pending.handshake()
        try:
            error, text = pending.call('list_tasks')
            self.assertTrue(error); self.assertIn('declined', text)
            error, text = pending.call('list_tasks')   # no second prompt right away
            self.assertTrue(error); self.assertIn('declined', text)
            self.assertIsNone(pending.secret_file())
        finally: pending.close()

class SwitchOff(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.probe = Probe('--agents-pairing=allow', '--agents-main-switch=off', name='off').start()
    @classmethod
    def tearDownClass(cls): cls.probe.stop()

    def test_every_request_is_denied_with_a_clear_message(self):
        helper = Helper(); helper.handshake()
        try:
            error, text = helper.call('list_tasks')
            self.assertTrue(error); self.assertIn('turned off in Taskfold Settings', text)
            self.assertIsNone(helper.secret_file())
        finally: helper.close()

class HelperAlone(unittest.TestCase):
    def test_the_app_not_running_is_a_clear_error_and_the_tool_list_still_works(self):
        fake = pathlib.Path(tempfile.mkdtemp(prefix='tf-fake-')) / 'Nothing.app'
        (fake / 'Contents/MacOS').mkdir(parents=True)
        (fake / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': 'com.example.agents.nothing-running', 'CFBundleShortVersionString': '9.9'}))
        copy = fake / 'Contents/MacOS/taskfold-mcp'
        shutil.copy2(APP / 'Contents/MacOS/taskfold-mcp', copy)
        helper = Helper(helper=copy)
        try:
            self.assertEqual(helper.handshake()['result']['serverInfo']['version'], '9.9')
            self.assertEqual(len(helper.request('tools/list')['result']['tools']), 6)
            error, text = helper.call('list_tasks')
            self.assertTrue(error); self.assertEqual(text, "Taskfold isn't running. Open Taskfold and try again.")
        finally: helper.close()

    def test_the_helper_only_runs_inside_an_app_bundle_and_prints_usage(self):
        out = subprocess.run([str(APP / 'Contents/MacOS/taskfold-mcp'), '--help'], capture_output=True, text=True, timeout=10)
        self.assertEqual(out.returncode, 0); self.assertIn('--connection', out.stdout)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(); parser.add_argument('--app', required=True, type=pathlib.Path)
    args, rest = parser.parse_known_args()
    APP = args.app.resolve()
    assert bundle_id(APP) != EVERYDAY, 'refusing to test against the everyday bundle ' + EVERYDAY
    assert str(APP) != str(pathlib.Path.home() / 'Library/Caches/TaskfoldBuild/release-mac/Build/Products/Release/Taskfold.app'), 'refusing the everyday app path'
    unittest.main(argv=[sys.argv[0], *rest], verbosity=2)
