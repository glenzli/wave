#!/usr/bin/env python3
"""Synthetic saved-project return through real Echo processes, with optional GUI.
This checks Echo's editing-stage boundary, not Shape Candidate acceptance.
No direct SQLite authoring, inference, user audio or global desktop input.
"""
import argparse
import json
from pathlib import Path
import subprocess
import time
from test_editor_stdio import Client, pcm, sha
from test_editor_stdio_composition import fixture, assert_same_quantized_audio
from test_editor_stdio_handoff import gui


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--gui', action='store_true')
    parser.add_argument('--blake3-command', type=Path, help='A BLAKE3 file hasher (e.g. b3sum); required with --gui.')
    args = parser.parse_args()
    if args.gui and not args.blake3_command:
        parser.error('--gui requires --blake3-command')
    app, root = args.app.resolve(strict=True), args.output.resolve()
    hasher = args.blake3_command.resolve(strict=True) if args.blake3_command else None
    root.mkdir(parents=True, exist_ok=False)
    source = root / 'synthetic-original.wav'
    fixture(source)
    original_hash = sha(source)
    clients = []
    report = {'binary':str(app), 'binary_sha256':sha(app), 'input_sha256':original_hash,
              'gui_requested':args.gui, 'scope':'Echo editing stage; Shape acceptance untested',
              'benchmark':False, 'tests':[]}
    def client(label, **arguments):
        value = Client(app, root, label, **arguments)
        clients.append(value)
        return value
    try:
        original = client('initial', source=source)
        assert original.ready['ok'], original.ready
        snapshot = original.ready['snapshot']
        assert snapshot['input_project_hash_blake3'] is None
        saved = original.send({'command':'apply','request_key':'stage-edit','base':snapshot['base'],
            'gain_centibels':-600,'trim':{'start_millis':600,'end_millis':3400},
            'fades':{'in_millis':250,'out_millis':400}})
        assert saved['ok'], saved
        copy = original.send({'command':'handoff','request_key':'human','base':saved['base'],
                              'destination':str(root/'human.echo')})
        assert copy['ok'], copy
        rendered = original.send({'command':'export','request_key':'before','base':saved['base'],
                                  'destination':str(root/'before.wav')})
        assert rendered['ok'], rendered
        original.close()
        project = Path(copy['output_path'])
        project_hash = copy['output_hash_blake3']
        expected_audio = rendered['output_path']
        expected_gain = -600
        if args.gui:
            human = gui(app, root/'human', project)
            project = Path(human['facts']['projectPath'])
            project_hash = subprocess.check_output([str(hasher),str(project)], text=True).split()[0]
            assert len(project_hash) == 64 and all(c in '0123456789abcdef' for c in project_hash)
            expected_audio = human['facts']['humanExport']
            expected_gain = -900
            report['human'] = human
        saved_file_hash = sha(project)
        stale = client('wrong-hash', project=project, project_hash='0'*64)
        assert stale.ready['error']['code'] == 'project_hash_conflict', stale.ready
        assert stale.proc.wait(timeout=10) == 2
        started = time.perf_counter()
        returned = client('returned', project=project, project_hash=project_hash)
        assert returned.ready['ok'], returned.ready
        ready = returned.ready['snapshot']
        report['project_open_ms'] = round((time.perf_counter()-started)*1000,3)
        session = Path(ready['session_root'])
        report['session'] = str(session)
        assert ready['input_project_hash_blake3'] == project_hash
        assert ready['saved_graph']['gain_centibels'] == expected_gain
        assert ready['base']['session_id'] != saved['base']['session_id']
        assert ready['base']['asset_id'] == saved['base']['asset_id']
        assert ready['base']['content_hash_blake3'] == saved['base']['content_hash_blake3']
        assert (session/'session.lock').is_file()
        assert returned.send({'command':'apply','request_key':'wrong-base','base':saved['base'],
                              'gain_centibels':0})['error']['code'] == 'base_conflict'
        locked = client('locked', resume=session)
        assert not locked.ready['ok'] and 'owned' in locked.ready['error']['message'], locked.ready
        assert locked.proc.wait(timeout=10) == 2
        cancelled = returned.send({'command':'preview','base':ready['base'],'gain_centibels':0,'timeout_ms':1})
        assert cancelled['error']['code'] == 'render_cancelled', cancelled
        assert returned.send({'command':'snapshot'})['base'] == ready['base']
        assert not list((session/'cache').rglob('.echo-tool-*'))
        assert sha(project) == saved_file_hash
        returned.close()
        report['tests'].append({'test':'pinned_project_input_identity_lock_stale_base_and_cancel','status':'pass'})
        # The session owns its copied media and input identity. A GUI Save or
        # moved project path after intake cannot redirect the pending return.
        project.rename(project.with_suffix('.moved.echo'))
        resumed = client('resumed', resume=session)
        assert resumed.ready['ok'], resumed.ready
        assert resumed.ready['snapshot'] == ready
        export = {'command':'export','request_key':'return-version','base':ready['base'],
                  'destination':str(root/'returned.wav')}
        receipt = resumed.send(export)
        assert receipt['ok'], receipt
        lsb = assert_same_quantized_audio(pcm(expected_audio), pcm(receipt['output_path']))
        assert len(pcm(receipt['output_path'])) == 134400*2*3
        assert resumed.send(export) == receipt
        conflict = resumed.send(dict(export,destination=str(root/'different.wav')))
        assert conflict['error']['code'] == 'request_key_conflict', conflict
        protected = resumed.send(dict(export,request_key='protect-original',destination=str(source)))
        assert not protected['ok'] and sha(source) == original_hash, protected
        later = resumed.send({'command':'apply','request_key':'later-edit','base':ready['base'],
                              'gain_centibels':-300})
        assert later['ok'], later
        assert resumed.send(export) == receipt
        resumed.close()
        again = client('again', resume=session)
        assert again.ready['snapshot']['input_project_hash_blake3'] == project_hash
        assert again.ready['snapshot']['base'] == later['base']
        assert again.send(export) == receipt
        again.close()
        report['tests'].append({'test':'close_reopen_return_exact_receipt_replay_after_later_edit','status':'pass',
            'pcm_max_lsb':lsb,'receipt':receipt,'original_unchanged':sha(source)==original_hash})
        report['status'] = 'passed'
    except BaseException as error:
        report['status'] = 'failed'; report['error'] = repr(error)
        raise
    finally:
        for index,value in enumerate(clients):
            (root/f'transcript-{index}.json').write_text(json.dumps({'ready':value.ready,'requests':value.transcript},indent=2))
            if value.proc.poll() is None:
                value.proc.terminate(); value.proc.wait(timeout=10)
            value.selector.close(); value.log.close()
        (root/'report.json').write_text(json.dumps(report,indent=2))


if __name__ == '__main__':
    main()
