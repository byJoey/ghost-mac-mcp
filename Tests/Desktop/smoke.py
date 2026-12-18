"""手动回归：只向本脚本创建的 AppKit 窗口投递事件。"""
import base64
import json
from pathlib import Path
import re
import select
import subprocess
import tempfile
import time
from contextlib import contextmanager

ROOT = Path(__file__).resolve().parents[2]


@contextmanager
def start(path):
    process = subprocess.Popen([path], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        yield process
    finally:
        process.stdin.close()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.terminate()
            process.wait(timeout=3)
            raise
        assert process.returncode == 0


def receive(process):
    if not select.select([process.stdout], [], [], 20)[0]:
        raise TimeoutError('Waiting for process reply')
    return json.loads(process.stdout.readline())


def main():
    with tempfile.TemporaryDirectory() as folder:
        fixture = Path(folder) / 'GhostMacFixture'
        subprocess.run(['swiftc', ROOT / 'Tests/Desktop/Fixture.swift', '-o', fixture], check=True)
        with start(ROOT / '.build/release/ghost-mac-mcp') as server, start(fixture) as app:
            target = receive(app)
            if 'error' in target:
                raise RuntimeError(target['error'])
            print('测试屏幕:', target['screen'])
            request_id = 0

            def call(name, fail=False, **args):
                nonlocal request_id
                request_id += 1
                request = dict(id=request_id, jsonrpc='2.0', method='tools/call',
                               params=dict(name=name, arguments=args))
                server.stdin.write(json.dumps(request) + '\n')
                server.stdin.flush()
                reply = receive(server)
                assert reply['id'] == request_id
                result = reply['result']
                text = result['content'][0]['text']
                assert result['isError'] == fail, text[:250]
                if fail:
                    return text
                if len(result['content']) == 1:
                    return json.loads(text)
                assert base64.b64decode(result['content'][1]['data']).startswith(b'\xff\xd8')
                return re.search(r'capture_id=([\w-]+)', text)[1], int(re.search(r'image=(\d+)x', text)[1])

            def state(command='Q'):
                app.stdin.write(command + '\n')
                app.stdin.flush()
                return receive(app)

            time.sleep(0.5)
            permissions = call('check_permissions')
            assert permissions['post_events'] and permissions['screen_recording'], 'Check macOS permissions'
            capture, width = call('screenshot_window', window_id=target['id'], max_dimension=1000)
            scale = width / target['width']

            def point(x, y):
                return dict(x=x * scale, y=(y + target['top']) * scale)

            click = dict(type='click', **point(100, 80))
            call('computer_actions', fail=True, capture_id=capture,
                 actions=[click, dict(type='keypress', keys=['invalid', 'a'])])
            assert state()['down'] == 0
            steps = [dict(type='move', **point(40, 40)), click, dict(type='type', text='后台输入42'),
                     dict(type='keypress', keys=['a']), dict(type='scroll', scroll_x=0, scroll_y=50, **point(100, 90)),
                     dict(type='drag', path=[point(100, 90), point(125, 110), point(150, 115)]),
                     dict(type='wait', ms=250), dict(type='screenshot')]
            after, _ = call('computer_actions', capture_id=capture, actions=steps)
            current = state()
            assert current['down'] == current['up'] == 2 and current['drags'] >= 1, current
            assert current['text'] == '后台输入42a' and current['scroll'] == -50, current
            assert (current['x'], current['y']) == (100, 80), current
            stale = call('computer_actions', fail=True, capture_id=capture, actions=[click])
            assert 'Stale' in stale or '已失效' in stale, stale
            state('R')
            time.sleep(0.25)
            assert 'completed_actions=0' in call('computer_actions', fail=True, capture_id=after, actions=[click])
            assert state()['down'] == 2
            print('窗口回读、坐标换算、整批预检、旧截图和尺寸变化保护通过。')


if __name__ == '__main__':
    main()
