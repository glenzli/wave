#!/usr/bin/env python3
"""Synthetic AI plan/review/commit and GUI continuation through the real binary.
No SQLite authoring, inference, live devices, global GUI input or performance claim.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
from test_editor_stdio import Client, pcm, sha
from test_editor_stdio_composition import fixture, assert_same_quantized_audio, assert_envelope
from test_editor_stdio_handoff import gui


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--app', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--blake3-command', required=True, type=Path)
    args = parser.parse_args()
    app, root, hasher = args.app.resolve(strict=True), args.output.resolve(), args.blake3_command.resolve(strict=True)
    root.mkdir(parents=True, exist_ok=False)
    clients = []
    report = {'binary':str(app),'binary_sha256':sha(app),'benchmark':False,'tests':[]}
    def client(label, **parameters):
        value=Client(app,root,label,**parameters); clients.append(value)
        assert value.ready['ok'],value.ready
        return value
    def snapshot(value):
        result=value.send({'command':'snapshot'}); assert result['ok'],result
        return result
    def planned(value, parameters):
        result=value.send(dict(command='validate',**parameters))
        assert result['ok'] and not result['render_checked'] and not result['authored_revision_appended'],result
        assert 'output_path' not in result
        return result
    def commit(value, parameters, plan, key):
        request=dict(command='apply',request_key=key,expected_graph_hash_blake3=plan['proposed_graph_hash_blake3'],**parameters)
        result=value.send(request)
        assert result['ok'] and result['base']['graph_hash_blake3']==plan['proposed_graph_hash_blake3'],result
        return result,request
    try:
        env={key:value for key,value in os.environ.items() if not key.startswith('ECHO_DEBUG_')}
        env.update(ECHO_DEBUG_EDITOR_SESSION_HOME=str(root/'discovery'),ECHO_INFER_ENDPOINT='http://127.0.0.1:1')
        discovery=subprocess.run([str(app),'--editor-stdio','--capabilities'],env=env,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=10)
        (root/'discovery-stderr.log').write_text(discovery.stderr)
        assert discovery.returncode==0,discovery.stdout
        assert len(discovery.stdout.splitlines())==1
        contract=json.loads(discovery.stdout)
        (root/'capabilities.json').write_text(json.dumps(contract,indent=2))
        assert contract['ok'] and contract['command']=='capabilities' and not contract['discovery_creates_session']
        assert not (root/'discovery').exists() and not (root/'discovery-Tools').exists()
        assert 'validate' in contract['operations']
        scale=contract['parameter_contracts']['gain_centibels']['integer_units_per_decibel']
        assert scale==100 and contract['parameter_contracts']['gain_centibels']['decibel_example']['decibels']==-6
        source=root/'synthetic-original.wav'; fixture(source)
        original_hash=sha(source); report['input_sha256']=original_hash
        first=client('first',source=source)
        assert first.send({'command':'capabilities'})==contract
        initial=snapshot(first); session=Path(initial['session_root'])
        assert initial['edit_context']['trim_change_supported']
        catalog_hash=sha(session/'catalog.sqlite')
        files_before=sorted(str(p.relative_to(session)) for p in session.rglob('*'))
        parameters={'base':initial['base'],'gain_centibels':-6*scale,
                    'trim':{'start_millis':600,'end_millis':3400},'fades':{'in_millis':250,'out_millis':400}}
        plan=planned(first,parameters)
        assert plan['planned_output_duration_millis']==2800
        for invalid in [dict(parameters,gain_centibels=1201),dict(parameters,gain_centibels=0.5),
                        dict(parameters,trim={'start_millis':600,'end_millis':600}),
                        dict(parameters,fades={'in_millis':2000,'out_millis':2000})]:
            rejected=first.send(dict(command='validate',**invalid)); assert not rejected['ok'],rejected
        assert sha(session/'catalog.sqlite')==catalog_hash
        assert sorted(str(p.relative_to(session)) for p in session.rglob('*'))==files_before
        assert snapshot(first)==initial
        report['tests'].append({'test':'stateless_discovery_exact_contract_units_and_read_only_validation','status':'pass'})
        original=first.send({'command':'preview','base':initial['base'],'gain_centibels':0})
        assert original['ok'],original
        preview=first.send(dict(command='preview',**parameters))
        assert preview['ok'] and preview['proposed_graph_hash_blake3']==plan['proposed_graph_hash_blake3'],preview
        residual=assert_envelope(pcm(original['output_path']),pcm(preview['output_path']),600,3400,250,400,-600)
        drift=first.send(dict(command='apply',request_key='first-edit',expected_graph_hash_blake3=preview['proposed_graph_hash_blake3'],**dict(parameters,gain_centibels=-300)))
        assert drift['error']['code']=='reviewed_graph_conflict',drift
        assert sha(session/'catalog.sqlite')==catalog_hash and snapshot(first)==initial
        saved,request=commit(first,parameters,plan,'first-edit')
        assert first.send(request)==saved
        stale=first.send(dict(command='validate',**parameters))
        assert stale['error']['code']=='base_conflict' and stale['current_base']==saved['base'],stale
        assert snapshot(first)['edit_context']['current_controls']==plan['controls']
        handoff=first.send({'command':'handoff','request_key':'human-copy','base':saved['base'],'destination':str(root/'human.echo')})
        assert handoff['ok'],handoff
        first.close()
        tool_db_hash=sha(session/'catalog.sqlite'); project_hash=sha(handoff['output_path'])
        report['tests'].append({'test':'real_preview_hash_guard_parameter_drift_and_analytic_pcm','status':'pass','relative_pcm_residual':residual})
        human=gui(app,root/'human',Path(handoff['output_path']))
        report['human']=human
        assert sha(session/'catalog.sqlite')==tool_db_hash and sha(handoff['output_path'])==project_hash
        human_project=Path(human['facts']['projectPath'])
        human_digest=subprocess.check_output([str(hasher),str(human_project)],text=True).split()[0]
        resumed=client('after-human',project=human_project,project_hash=human_digest)
        human_saved=snapshot(resumed)
        assert human_saved['input_project_hash_blake3']==human_digest
        controls=human_saved['edit_context']['current_controls']
        assert controls['gain_centibels']==-900 and controls['trim']==parameters['trim'] and controls['fades']==parameters['fades']
        next_parameters={'base':human_saved['base'],'gain_centibels':-300}
        next_plan=planned(resumed,next_parameters)
        assert next_plan['controls']['trim']==controls['trim'] and next_plan['controls']['fades']==controls['fades']
        next_preview=resumed.send(dict(command='preview',**next_parameters))
        assert next_preview['ok'] and next_preview['proposed_graph_hash_blake3']==next_plan['proposed_graph_hash_blake3']
        next_residual=assert_envelope(pcm(original['output_path']),pcm(next_preview['output_path']),600,3400,250,400,-300)
        next_saved,next_request=commit(resumed,next_parameters,next_plan,'ai-followup')
        # Reversing a known gain/trim/fade change is an explicit new CAS edit.
        # This does not claim an arbitrary saved-history restore operation.
        undo_parameters=dict(base=next_saved['base'],**controls)
        undo_plan=planned(resumed,undo_parameters)
        assert undo_plan['proposed_graph_hash_blake3']==human_saved['base']['graph_hash_blake3']
        undone,undo_request=commit(resumed,undo_parameters,undo_plan,'reverse-known-edit')
        undo_export=resumed.send({'command':'export','request_key':'undo-audio','base':undone['base'],'destination':str(root/'reversed.wav')})
        assert undo_export['ok'],undo_export
        undo_lsb=assert_same_quantized_audio(pcm(undo_export['output_path']),pcm(human['facts']['humanExport']))
        redo_parameters={'base':undone['base'],'gain_centibels':-300}
        redo_plan=planned(resumed,redo_parameters)
        redone,_=commit(resumed,redo_parameters,redo_plan,'redo-known-edit')
        assert redone['base']['graph_hash_blake3']==next_saved['base']['graph_hash_blake3']
        assert resumed.send(next_request)==next_saved and resumed.send(undo_request)==undone
        delivery={'command':'export','request_key':'final-delivery','base':redone['base'],'destination':str(root/'delivery.wav')}
        exported=resumed.send(delivery)
        assert exported['ok'],exported
        final_lsb=assert_same_quantized_audio(pcm(exported['output_path']),pcm(next_preview['output_path']))
        return_root=Path(human_saved['session_root']); resumed.close()
        reopened=client('reopened',resume=return_root)
        assert reopened.send(next_request)==next_saved and reopened.send(delivery)==exported
        assert sha(source)==original_hash
        assert snapshot(reopened)['base']==redone['base']
        reopened.close()
        report['tests'].append({'test':'human_save_ai_resume_reverse_redo_export_and_reopen_receipts','status':'pass',
            'relative_pcm_residual':next_residual,'reverse_gui_pcm_max_lsb':undo_lsb,'final_preview_pcm_max_lsb':final_lsb,
            'original_unchanged':True,'receipt':exported})
        report['status']='passed'
    except BaseException as error:
        report.update(status='failed',error=repr(error)); raise
    finally:
        for index,value in enumerate(clients):
            (root/f'transcript-{index}.json').write_text(json.dumps({'ready':value.ready,'requests':value.transcript},indent=2))
            if value.proc.poll() is None:
                value.proc.terminate(); value.proc.wait(timeout=10)
            value.selector.close(); value.log.close()
        (root/'report.json').write_text(json.dumps(report,indent=2))


if __name__=='__main__':
    main()
