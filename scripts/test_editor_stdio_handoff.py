#!/usr/bin/env python3
"""Synthetic stdio-to-portable-project handoff and opt-in offscreen GUI continuation.
SQLite is read-only except a named failure trigger in this test's own tool catalog.
No inference, user audio, performance benchmark or global desktop interaction.
"""
import argparse
import json
import os
from pathlib import Path
import sqlite3
import subprocess
from test_editor_stdio import Client, pcm, sha
from test_editor_stdio_composition import fixture, assert_same_quantized_audio, assert_envelope


def read_db(path):
    return sqlite3.connect(path.resolve().as_uri() + '?mode=ro', uri=True)


def gui(app, root, project, reopening=False):
    root.mkdir()
    for name in ['qt-home', 'xdg-config', 'xdg-data']:
        (root / name).mkdir()
    env = {key:value for key,value in os.environ.items() if not key.startswith('ECHO_DEBUG_')}
    env.update(QT_QPA_PLATFORM='offscreen', QT_QUICK_BACKEND='software', QSG_RHI_BACKEND='software',
               CFFIXED_USER_HOME=str(root / 'qt-home'), XDG_CONFIG_HOME=str(root / 'xdg-config'),
               XDG_DATA_HOME=str(root / 'xdg-data'), ECHO_INFER_ENDPOINT='http://127.0.0.1:1',
               ECHO_DEBUG_TOOL_HANDOFF='1', ECHO_DEBUG_INDEPENDENT_ROOT=str(root),
               ECHO_DEBUG_INDEPENDENT_REPORT=str(root / 'report.json'))
    if reopening:
        env['ECHO_DEBUG_INDEPENDENT_REOPEN'] = '1'
    qt_paths = {kind:subprocess.check_output(['qtpaths6', '--writable-path', kind], env=env, text=True).strip()
                for kind in ['GenericDataLocation', 'GenericConfigLocation']}
    assert all(Path(path).is_relative_to(root / 'qt-home') for path in qt_paths.values()), qt_paths
    with (root / 'stderr.log').open('wb') as log:
        process = subprocess.run([str(app), '--project', str(project)], env=env, cwd=root,
                                 stdout=log, stderr=subprocess.STDOUT, timeout=90, check=False)
    result = json.loads((root / 'report.json').read_text())
    assert process.returncode == 0 and result['ok'], result
    diagnostic = (root / 'stderr.log').read_text(errors='replace')
    for error in ['ReferenceError:', 'TypeError:', 'is not a type', 'Cannot assign to non-existent property']:
        assert error not in diagnostic, diagnostic
    result['isolated_qt_paths'] = qt_paths
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--gui', action='store_true', help='Also run two isolated offscreen GUI consumers after coordination.')
    args = parser.parse_args()
    app, root = args.app.resolve(strict=True), args.output.resolve()
    root.mkdir(parents=True, exist_ok=False)
    source = root / 'synthetic-original.wav'
    fixture(source)
    original_hash = sha(source)
    clients = []
    report = {'binary':str(app), 'binary_sha256':sha(app), 'input_sha256':original_hash,
              'gui_requested':args.gui, 'benchmark':False, 'tests':[]}
    try:
        client = Client(app, root, 'initial', source=source)
        clients.append(client)
        assert client.ready['ok'], client.ready
        initial = client.ready['snapshot']
        base = initial['base']
        session = Path(initial['session_root'])
        report['session'] = str(session)
        capabilities = client.send({'command':'capabilities'})
        assert 'handoff' in capabilities['operations'], capabilities
        original = client.send({'command':'preview','base':base,'gain_centibels':0})
        assert original['ok'], original
        apply = {'command':'apply','request_key':'composed','base':base,'gain_centibels':-600,
                 'trim':{'start_millis':600,'end_millis':3400},'fades':{'in_millis':250,'out_millis':400}}
        saved = client.send(apply)
        assert saved['ok'], saved
        export = {'command':'export','request_key':'delivery','base':saved['base'],'destination':str(root / 'tool.wav')}
        tool = client.send(export)
        assert tool['ok'], tool
        project = root / 'handoff.echo'
        handoff = {'command':'handoff','request_key':'human-copy','base':saved['base'],'destination':str(project)}
        delivered = client.send(handoff)
        assert delivered['ok'] and delivered['human_open_arguments'] == ['--project',str(project)], delivered
        assert not delivered['tool_identity_in_project'] and not delivered['tool_previews_in_project']
        project_hash = sha(project)
        with read_db(project) as db:
            assert db.execute("SELECT count(*) FROM catalog_meta WHERE key GLOB 'editor_tool_v1/*'").fetchone()[0] == 0
            assert db.execute("SELECT count(*) FROM editor_project_files WHERE path GLOB 'cache/tool-previews/*'").fetchone()[0] == 0
            assert db.execute('SELECT count(*) FROM assets').fetchone()[0] == 1
        with read_db(session / 'catalog.sqlite') as db:
            assert db.execute("SELECT count(*) FROM catalog_meta WHERE key GLOB 'editor_tool_v1/request/*'").fetchone()[0] == 3
            assert db.execute('SELECT count(*) FROM render_exports').fetchone()[0] == 1
        assert (session / 'cache/tool-previews').is_dir()
        assert client.send({'command':'snapshot'})['base'] == saved['base']
        assert client.send(handoff) == delivered
        assert client.send(dict(handoff,destination=str(root/'different.echo')))['error']['code'] == 'request_key_conflict'
        rejected = client.send(dict(handoff,request_key='existing'))
        assert not rejected['ok'] and sha(project) == project_hash, rejected
        alias = root / 'original-alias.echo'
        os.link(source, alias)
        assert not client.send(dict(handoff,request_key='alias',destination=str(alias)))['ok']
        assert sha(source) == original_hash
        assert not list(root.glob('.echo-handoff-*.partial')) and not list(root.glob('.echo-project-*.partial'))
        report['tests'].append({'test':'independent_saved_copy_no_clobber_and_exact_replay','status':'pass','project_sha256':project_hash})
        database = session / 'catalog.sqlite'
        with sqlite3.connect(database) as db:
            db.execute("CREATE TRIGGER reject_handoff_receipt BEFORE UPDATE ON catalog_meta WHEN NEW.key GLOB 'editor_tool_v1/request/*' BEGIN SELECT RAISE(ABORT,'injected handoff receipt failure'); END")
        retry = dict(handoff,request_key='recover',destination=str(root/'recovered.echo'))
        partial = client.send(retry)
        assert partial['status'] == 'published_unrecorded' and not partial['ok'], partial
        candidate = Path(partial['candidate_path'])
        assert candidate.is_file() and Path(partial['output_path']).is_file()
        assert client.send(dict(apply,request_key='blocked',base=saved['base']))['error']['code'] == 'pending_handoff'
        assert client.send(dict(export,request_key='blocked-export',destination=str(root/'blocked.wav')))['error']['code'] == 'pending_handoff'
        client.close()
        with sqlite3.connect(database) as db:
            db.execute('DROP TRIGGER reject_handoff_receipt')
        resumed = Client(app, root, 'resumed', resume=session)
        clients.append(resumed)
        assert resumed.ready['ok'], resumed.ready
        assert resumed.ready['snapshot']['pending_handoff_request_key'] == 'recover'
        recovered = resumed.send(retry)
        assert recovered['ok'] and not candidate.exists(), recovered
        assert resumed.send(retry) == recovered and resumed.send(handoff) == delivered
        assert resumed.send(apply) == saved and resumed.send(export) == tool
        assert resumed.send({'command':'snapshot'})['pending_handoff_request_key'] is None
        report['tests'].append({'test':'published_unrecorded_blocks_mutation_and_recovers_after_process_reopen','status':'pass'})
        if args.gui:
            tool_db_hash = sha(database)
            first = gui(app,root/'human',project)
            assert all(first['facts']['sourceConflict'].values()), first
            assert first['facts']['cancelKeptDraft'] and first['facts']['undoRedo'], first
            assert sha(database) == tool_db_hash and sha(project) == project_hash
            assert Path(first['workspace']) != session and Path(first['workspace']).is_relative_to(root/'human')
            first_lsb = assert_same_quantized_audio(pcm(tool['output_path']),pcm(first['facts']['firstExport']))
            changed = pcm(first['facts']['humanExport'])
            residual = assert_envelope(pcm(original['output_path']),changed,600,3400,250,400,-900)
            human_project = Path(first['facts']['projectPath'])
            second = gui(app,root/'human-reopened',human_project,True)
            second_lsb = assert_same_quantized_audio(changed,pcm(second['facts']['firstExport']))
            assert first['facts']['humanRevision'] == second['facts']['openedRevision']
            assert sha(database) == tool_db_hash and sha(project) == project_hash
            assert resumed.send(handoff) == delivered and resumed.send(apply) == saved
            assert resumed.send({'command':'snapshot'})['base'] == saved['base']
            report['tests'].append({'test':'real_gui_handoff_conflict_cancel_edit_export_save_reopen','status':'pass',
                'gui_before_human_max_lsb':first_lsb,'gui_reopen_max_lsb':second_lsb,
                'human_relative_pcm_residual':residual,'source_tool_catalog_unchanged':True,
                'source_project_unchanged':True,'first':first,'reopened':second})
        resumed.close()
        assert sha(source) == original_hash
        owned = next((session/'media').glob('*/*.wav'))
        assert sha(owned) == original_hash
        report['status'] = 'passed'
    except BaseException as error:
        report['status'] = 'failed'
        report['error'] = repr(error)
        raise
    finally:
        for index,client in enumerate(clients):
            (root/f'transcript-{index}.json').write_text(json.dumps({'ready':client.ready,'requests':client.transcript},indent=2))
            if client.proc.poll() is None:
                client.proc.terminate(); client.proc.wait(timeout=10)
            client.log.close()
        (root/'report.json').write_text(json.dumps(report,indent=2))


if __name__ == '__main__':
    main()
