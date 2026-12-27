//! Opt-in real packaged workflow fixture for Wave / Vox. Uses the same dialog,
 //! CXX request/adoption service, document Undo and portable save paths as users.
import QtQuick
Item {
    id: smoke
    required property var shell
    required property var assembly
    required property var dubbing
    required property string fixtureRoot
    required property string mode
    required property string phase
    property int stage: 0
    property string reportJson: ""
    property int ticks: 0
    property var facts: ({})
    property var before: null
    property var priorRevision: null
    property var receipt: null
    function require(value,message) {if(!value)throw new Error(message);}
    function authored(value) {return assembly.authoredJson(value);}
    function clipEnd(c) {return c.timelineStartMillis+c.sourceEndMillis-c.sourceStartMillis;}
    function checkGeometry() {
        const after=assembly.document;const tracks=before.tracks;
        const voice=after.tracks.reduce((all,t)=>all.concat(t.clips),[]).find(c=>c.id===receipt.clip_id);
        require(voice && voice.sourceEndMillis===dubbingDuration(),"returned clip geometry does not match audio");
        if(mode==="overlay") {
            require(after.tracks.length===tracks.length+1,"overlay did not add one track");
            require(JSON.stringify(after.tracks.slice(0,tracks.length))===JSON.stringify(tracks),"overlay moved original content");
            require(voice.timelineStartMillis===1000,"overlay start");
        } else if(mode==="replace") {
            require(JSON.stringify(after.tracks[1])===JSON.stringify(tracks[1]),"replacement modified other track");
            const old=tracks[0].clips[0], left=after.tracks[0].clips.find(c=>c.id===old.id);
            const right=after.tracks[0].clips.find(c=>c.assetId===old.assetId&&c.timelineStartMillis===3500);
            require(left&&right&&clipEnd(left)===1000,"replacement did not retain both boundaries");
            require(voice.timelineStartMillis===1000&&clipEnd(voice)<=3500,"replacement overflow");
        } else if(mode==="insert") {
            require(after.tracks.length===tracks.length,"insert created a new track");
            const length=dubbingDuration();
            for(let i=0;i<tracks.length;++i) {
                const old=tracks[i].clips[0], left=after.tracks[i].clips.find(c=>c.id===old.id);
                const right=after.tracks[i].clips.find(c=>c.assetId===old.assetId&&c.timelineStartMillis===1000+length);
                require(left&&right&&clipEnd(left)===1000&&left.sourceEndMillis===right.sourceStartMillis,"crossing clip was not split on track "+i);
            }
            require(voice.timelineStartMillis===1000,"insert start");
        }
        require(backend.listAssets().some(a=>a.id===receipt.asset_id&&a.hasGeneratedSource),"AI source disclosure missing");
        require(backend.projectMaterials(after.id).some(a=>a.id===receipt.asset_id || a===receipt.asset_id),"voice not present in project materials");
    }
    function dubbingDuration() {return receipt.manifest.duration_ms;}
    function complete() {facts.ok=true;reportJson=JSON.stringify(facts);stage=9;}
    Timer {
        interval:200;running:!!smoke.fixtureRoot && !!smoke.phase && !smoke.reportJson;repeat:true
        onTriggered: {
            try {
                if(++smoke.ticks>600)throw new Error("Wave Vox smoke timeout at stage "+smoke.stage);
                if(!shell.ready||independentEditor.busy)return;
                if(smoke.phase==="prepare" || smoke.phase==="launch") {
                    if(smoke.stage===0) {
                        if(shell.assets.length<2)return;
                        shell.showMultitrack();
                        smoke.require(assembly.hasDocument&&assembly.tracks.length===2,"two-track fixture missing");
                        smoke.require(assembly.durationMillis>=4000,"fixture duration");
                        assembly.selectTimeRange(1000, 3500);
                        smoke.require(dubbing.present("你好，欢迎来到声音编辑器。"), "dubbing dialog did not open");
                        smoke.require(dubbing.startValue === 1000 && dubbing.endValue === 3500,
                            "Vox did not use Wave's selected time range");
                        dubbing.close();
                        const target={mode:smoke.mode,track_id:assembly.tracks[0].id,clip_id:null,start_ms:1000,end_ms:smoke.mode==="insert"?1000:3500};
                        const made=dubbing.createRequestForCurrent(target,"你好，欢迎来到声音编辑器。","Wave integration QA, synthetic inputs.",false);
                        smoke.require(made&&!made.error,dubbing.errorText);
                        smoke.facts.request_path=made.request_path;smoke.facts.request_id=made.request.request_id;
                        smoke.facts.project_id=assembly.document.id;smoke.facts.mode=smoke.mode;
                        smoke.facts.revision=assembly.document.revisionId;
                        if(smoke.phase==="launch") {
                            const launched=voxDubbing.launch(made.request.request_id);
                            smoke.require(launched.ok,launched.error);
                            smoke.facts.vox_pid=launched.pid;
                        }
                        independentEditor.saveProject("file://"+smoke.fixtureRoot+"/"+smoke.mode+".wave");smoke.stage=1;return;
                    }
                    if(smoke.stage===1) {
                        smoke.require(!independentEditor.errorText,independentEditor.errorText);
                        smoke.facts.project_path=independentEditor.projectPath;smoke.complete();
                    }
                } else if(smoke.phase==="apply") {
                    if(smoke.stage===0) {
                        smoke.require(assembly.hasDocument && assembly.tracks.length===2,"saved arrangement did not reopen");
                        smoke.before=assembly.clone(assembly.document);smoke.priorRevision=assembly.document.revisionId;
                        dubbing.refreshTasks(false);
                        const task=dubbing.tasks.find(t=>t.request.mode===smoke.mode && t.status==="returned");
                        smoke.require(!!task,"returned request not found");
                        dubbing.standalone=false;
                        smoke.require(dubbing.reviewRequest(task.request.request_id),dubbing.errorText);
                        smoke.receipt=dubbing.applyReviewed();
                        smoke.require(!!smoke.receipt,dubbing.errorText);
                        smoke.require(assembly.document.revisionId>smoke.priorRevision,"new revision missing");
                        smoke.checkGeometry();
                        const applied=smoke.authored(assembly.document);
                        smoke.require(assembly.undoStack.length===1,"dubbing is not one undo step");
                        assembly.undo();smoke.require(smoke.authored(assembly.document)===smoke.authored(smoke.before),"Undo did not restore original arrangement");
                        smoke.require(!dubbing.reviewRequest(task.request.request_id),"request replay after Undo was accepted");
                        assembly.redo();smoke.require(smoke.authored(assembly.document)===applied,"Redo did not restore applied arrangement");
                        smoke.require(!!assembly.saveRevision(),"could not checkpoint Redo");
                        smoke.facts.request_id=task.request.request_id;smoke.facts.asset_id=smoke.receipt.asset_id;smoke.facts.clip_id=smoke.receipt.clip_id;
                        smoke.facts.duration_ms=smoke.dubbingDuration();smoke.facts.mode=smoke.mode;smoke.facts.undo=true;smoke.facts.redo=true;
                        smoke.facts.revision=assembly.document.revisionId;
                        const file="file://"+smoke.fixtureRoot+"/"+smoke.mode+"-applied.wave";
                        independentEditor.saveProject(file);smoke.stage=1;return;
                    }
                    if(smoke.stage===1) {
                        smoke.require(!independentEditor.errorText,independentEditor.errorText);
                        smoke.facts.project_path=independentEditor.projectPath;
                        soundAssemblyController.exportAssembly(assembly.document,"file://"+smoke.fixtureRoot+"/"+smoke.mode+"-mix.wav");
                        smoke.stage=2;return;
                    }
                    if(smoke.stage===2 && !soundAssemblyController.running) {
                        smoke.require(soundAssemblyController.hasResult&&!soundAssemblyController.errorText,soundAssemblyController.errorText);
                        smoke.facts.mix_path=soundAssemblyController.outputPath;smoke.complete();
                    }
                } else if(smoke.phase==="reopen") {
                    smoke.require(assembly.hasDocument,"applied project missing");
                    dubbing.refreshTasks(false);
                    const task=dubbing.tasks.find(t=>t.request.mode===smoke.mode && t.status==="applied");
                    smoke.require(!!task,"durable adoption receipt is missing");
                    smoke.require(!dubbing.reviewRequest(task.request.request_id),"applied request was replayable");
                    smoke.require(backend.listAssets().some(a=>a.hasGeneratedSource),"generated material is missing after reopen");
                    smoke.facts.revision=assembly.document.revisionId;smoke.facts.mode=smoke.mode;smoke.facts.replay_rejected=true;smoke.complete();
                } else if(smoke.phase==="legacy") {
                    if(smoke.stage===0) {
                        smoke.require(assembly.hasDocument && assembly.tracks.length===2,"legacy project did not reopen");
                        smoke.require(independentEditor.projectPath.endsWith(".echo"),"legacy path was silently migrated");
                        smoke.facts.legacy_path=independentEditor.projectPath;
                        independentEditor.saveProject("file://"+smoke.fixtureRoot+"/legacy-saved.wave");smoke.stage=1;return;
                    }
                    if(smoke.stage===1) {
                        smoke.require(!independentEditor.errorText,independentEditor.errorText);
                        smoke.require(independentEditor.projectPath.endsWith(".wave"),"new extension missing");
                        smoke.facts.project_path=independentEditor.projectPath;smoke.complete();
                    }
                } else if(smoke.phase==="standalone") {
                    if(smoke.stage===0) {
                        if(!dubbing.reviewed)return;
                        smoke.require(dubbing.standalone&&dubbing.reviewed.manifest.request_blake3===null,"standalone candidate incorrect");
                        smoke.receipt=dubbing.applyReviewed();smoke.require(!!smoke.receipt,dubbing.errorText);
                        const adopted=backend.listAssets().find(a=>a.id===smoke.receipt.asset_id);
                        smoke.require(assembly.hasDocument&&adopted&&adopted.hasGeneratedSource,"standalone clip was not admitted with disclosure");
                        smoke.require(adopted.sourceDisclosure.sources[0].origin==="vox_handoff"&&adopted.sourceDisclosure.sources[0].voxHandoff.manifest.request_id===smoke.receipt.request_id,"Vox provenance was not projected");
                        smoke.facts.duration_ms=smoke.dubbingDuration();
                        independentEditor.saveProject("file://"+smoke.fixtureRoot+"/standalone.wave");smoke.stage=1;return;
                    }
                    if(smoke.stage===1) {smoke.require(!independentEditor.errorText,independentEditor.errorText);smoke.facts.project_path=independentEditor.projectPath;smoke.complete();}
                }
            } catch(e) {smoke.facts.ok=false;smoke.facts.error=String(e);smoke.reportJson=JSON.stringify(smoke.facts);}
        }
    }
}
