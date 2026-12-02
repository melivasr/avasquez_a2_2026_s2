(() => {
  "use strict";
  const models = {
    sequential: ["Sequential", "#536779"], simd: ["CPU SIMD", "#71569a"],
    gpu: ["GPU", "#227e78"], fpga: ["FPGA", "#aa5429"],
  };
  const keys = Object.keys(models);
  const data = window.METRICAS || {};
  const points = [1, 5, 10, 15, 20, 25, 30];
  const standardSizes = [100, 500, 1000, 2500, 5000, 10000, 20000, 30000, 60000];
  const scalabilityEpochs = 5;
  const $ = id => document.getElementById(id);
  const numeric = v => v != null && v !== "" && Number.isFinite(Number(v)) ? Number(v) : null;
  const fmt = (v, digits = 2) => {
    const n = numeric(v);
    if (n === null) return "—";
    if (n !== 0 && (Math.abs(n) >= 1e7 || Math.abs(n) < .001)) return n.toExponential(2).replace(".", ",");
    return n.toLocaleString("es-CR", {maximumFractionDigits: digits});
  };
  const mean = (rows, key) => {
    const values = rows.map(r => numeric(r[key])).filter(v => v !== null);
    return values.length ? values.reduce((a,b) => a+b,0)/values.length : null;
  };
  const campaigns = model => (data[model] || []).filter(c => !c.metadata.validacion).slice().reverse();
  const cohort = c => JSON.stringify(["dataset","precarga","seed","learning_rate","topologia","orden"].map(k => c.metadata[k]));
  const isMain = c => c.metadata.experimento === "A" && c.metadata.epocas === 30 && c.metadata.imagenes?.length === 1 && c.metadata.imagenes[0] === 10000;
  const ref = campaigns("sequential").find(isMain);
  const anchor = ref || keys.flatMap(campaigns).find(isMain) || campaigns("sequential").find(c => c.metadata.experimento === "B") || keys.flatMap(campaigns).find(c => c.metadata.experimento === "B");
  const compatible = c => !anchor || cohort(c) === cohort(anchor);
  const main = Object.fromEntries(keys.map(k => [k, campaigns(k).find(c => isMain(c) && compatible(c))]));
  const scaling = Object.fromEntries(keys.map(k => {
    const choices=campaigns(k).filter(c=>compatible(c) && c.metadata.experimento==="B" && c.metadata.epocas===scalabilityEpochs);
    return [k,choices.find(c=>standardSizes.every(n=>c.metadata.imagenes?.includes(n))) || choices[0]];
  }));
  const summary = model => main[model]?.summary?.[0];
  const el = (tag, cls, text) => {
    const n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  };
  const svg = (tag, attrs = {}, text) => {
    const n = document.createElementNS("http://www.w3.org/2000/svg", tag);
    Object.entries(attrs).forEach(([k,v]) => n.setAttribute(k,v));
    if (text != null) n.textContent = text;
    return n;
  };
  function section(parent, slug, title, note) {
    const node = el("section","report-section");
    node.id = parent.id + "-" + slug;
    node.append(el("h3", "", title));
    if (note) node.append(el("p","method",note));
    parent.append(node);
    return node;
  }
  const grid = parent => parent.appendChild(el("div","figures"));
  const empty = (parent, text = "Sin mediciones disponibles para esta configuración.") =>
    parent.append(el("p","empty",text));
  function table(parent, columns, rows) {
    if (!rows.length) return;
    const scroller = el("div","table-scroll compact");
    const node = el("table"), head = el("thead"), body = el("tbody");
    const titles = el("tr");
    columns.forEach(v => {const th = el("th","",v); th.scope = "col"; titles.append(th);});
    head.append(titles);
    rows.forEach(r => {
      const tr = el("tr");
      r.forEach((v,i) => {
        const cell = el(i ? "td" : "th","",v ?? "—");
        if (!i) cell.scope = "row";
        tr.append(cell);
      });
      body.append(tr);
    });
    node.append(head,body);
    scroller.append(node);
    parent.append(scroller);
  }
  function metrics(parent, pairs) {
    const dl = el("dl","indicators");
    pairs.forEach(([name,value]) => {
      const item = el("div");
      item.append(el("dt","",name),el("dd","",value ?? "—"));
      dl.append(item);
    });
    parent.append(dl);
  }
  function chart(parent, {title, xLabel, yLabel, series, bars, reference, axisMax, log = false, logX = log, roundedY = false, ticks, referenceLabel}) {
    const column = Boolean(bars);
    const all = column ? bars : series.flatMap(s => s.values);
    const observations = all.filter(p => p.y != null && Number.isFinite(p.y) && (!logX || p.x > 0) && (!log || p.y > 0));
    if (!observations.length && (reference == null || !ticks?.length || column)) return false;
    const figure = el("figure","figure");
    figure.append(el("figcaption","",title));
    const width = 580, height = 320, left=84, right=560, top=24, bottom=244;
    const root = svg("svg",{viewBox:`0 0 ${width} ${height}`,role:"img","aria-label":`${title}. ${xLabel}; ${yLabel}`});
    const line = (x1,y1,x2,y2,color,extra={}) => root.append(svg("line",{x1,y1,x2,y2,stroke:color,...extra}));
    const label = (x,y,text,extra={}) => root.append(svg("text",{x,y,...extra},text));
    const scale = n => log ? Math.log10(n) : n;
    const scaleX = logX ? Math.log10 : n => n;
    const xs = observations.map(p=>scaleX(p.x));
    const extent = ticks ? [...xs,...ticks.map(scaleX)] : xs;
    const minX = Math.min(...extent), maxX = Math.max(...extent);
    const lower = log ? scale(Math.min(...observations.map(p=>p.y))) : 0;
    const topValue = Math.max(lower + (log ? .2 : Number.EPSILON), scale(Math.max(axisMax || 0,reference || 0,
      ...observations.map(p=>Math.max(p.hi ?? p.y,p.y))) || 1));
    const magnitude = 10**Math.floor(Math.log10(topValue/4));
    const step = roundedY ? [1,2,2.5,5,10].map(n=>n*magnitude).find(n=>n >= topValue/4) : null;
    const divisions = step ? Math.ceil(topValue/step) : 4;
    const upper = step ? divisions*step : topValue;
    const y = n => bottom-(scale(n)-lower)/(upper-lower)*(bottom-top);
    const x = n => column ? left+(n+.5)*(right-left)/bars.length :
      minX === maxX ? (left+right)/2 : left+(scaleX(n)-minX)/(maxX-minX)*(right-left);
    for (let i=0;i<=divisions;i++) {
      const value=lower+(upper-lower)*i/divisions, tick=log ? 10**value : value;
      line(left,y(tick),right,y(tick),"#e1e6e7");
      label(left-8,y(tick)+4,fmt(tick),{"text-anchor":"end"});
    }
    line(left,bottom,right,bottom,"#7a8a91");
    line(left,top,left,bottom,"#7a8a91");
    if (reference != null) {
      line(left,y(reference),right,y(reference),"#748389",{"stroke-dasharray":"5 4"});
      if (referenceLabel) label(right-4,y(reference)-6,referenceLabel,{"text-anchor":"end"});
    }
    label((left+right)/2,307,xLabel,{"text-anchor":"middle",class:"axis-label"});
    label(16,(top+bottom)/2,yLabel,{"text-anchor":"middle",transform:`rotate(-90 16 ${(top+bottom)/2})`,class:"axis-label"});
    const error = (p, px) => {
      if (p.lo == null || p.hi == null || log) return;
      const a=y(Math.max(0,p.lo)), b=y(p.hi);
      line(px,a,px,b,"#293943",{"stroke-width":1.3});
      line(px-4,a,px+4,a,"#293943");
      line(px-4,b,px+4,b,"#293943");
    };
    if (column) {
      const w=Math.min(54,(right-left)/bars.length*.5);
      bars.forEach((p,i) => {
        const px=x(i);
        label(px,bottom+19,p.label,{"text-anchor":"middle"});
        if (p.y == null) {label(px,bottom-8,"—",{"text-anchor":"middle"}); return;}
        root.append(svg("rect",{x:px-w/2,y:y(p.y),width:w,height:bottom-y(p.y),fill:p.color}));
        error(p,px);
        label(px,y(Math.max(p.y,p.hi ?? p.y))-6,fmt(p.y),{"text-anchor":"middle",class:"bar-label"});
      });
    } else {
      const axis=ticks || [...new Set(observations.map(p=>p.x))].sort((a,b)=>a-b);
      let previous=-Infinity;
      axis.forEach(v=>{
        const px=x(v);
        if (px<left || px>right || px-previous<42) return;
        line(px,bottom,px,bottom+4,"#7a8a91");
        label(px,bottom+19,fmt(v),{"text-anchor":"middle"});
        previous=px;
      });
      [...series.filter(s=>!s.baseline), ...series.filter(s=>s.baseline)].forEach(s=>{
        let last=null;
        s.values.forEach(p=>{
          if (p.y == null || (logX && p.x<=0) || (log && p.y<=0)) {last=null;return;}
          const px=x(p.x), py=y(p.y);
          if (last && !s.scatter) line(last[0],last[1],px,py,s.color,{"stroke-width":2,...(s.theory||s.baseline?{"stroke-dasharray":"6 3"}:{})});
          if (!s.theory) {
            error(p,px);
            const marker=svg("circle",{cx:px,cy:py,r:s.baseline?5.5:3.5,
              fill:s.baseline?"none":s.color,stroke:s.baseline?s.color:"none",
              "stroke-width":s.baseline?1.6:0,
            });
            marker.append(svg("title",{},`${s.name} · ${xLabel}: ${fmt(p.x)} · ${yLabel}: ${fmt(p.y,8)}`));
            root.append(marker);
          }
          last=[px,py];
        });
      });
    }
    figure.append(root);
    if (!column) {
      const legend=el("ul","legend");
      series.filter(s=>s.values.some(p=>p.y!=null)).forEach(s=>{
        const item=el("li","",s.name);
        item.style.setProperty("--series",s.color);
        if (s.baseline) item.classList.add("legend-baseline");
        legend.append(item);
      });
      if (legend.children.length) figure.append(legend);
    }
    parent.append(figure);
    return true;
  }

  const metricDefs = [
    ["Tiempo total de ejecución","Escalabilidad del tiempo de ejecución","Tiempo de entrenamiento (s)","tiempo_total_media_ms","tiempo_total_ic95",.001],
    ["Speedup respecto a Sequential","Escalabilidad del speedup","Speedup (×)","speedup_media","speedup_ic95",1,1],
    ["Eficiencia paralela","Escalabilidad de la eficiencia paralela","Eficiencia paralela (%)","eficiencia_media","eficiencia_ic95",100,100],
    ["Throughput del entrenamiento","Escalabilidad del throughput","Imágenes procesadas por segundo (img/s)","throughput_img_s_media","throughput_ic95",1],
  ];
  const scaled = (row,key,factor=1) => {
    const n=numeric(row?.[key]); return n===null ? null : n*factor;
  };
  const observation = (row,key,ci,factor) => ({y:scaled(row,key,factor),
    lo:ci ? scaled(row,ci+"_inferior",factor) : null, hi:ci ? scaled(row,ci+"_superior",factor) : null});
  const implementation = (model, values) => ({name:models[model][0],color:models[model][1],baseline:model==="sequential",values});
  const scalingRows = m => (scaling[m]?.summary || []).map(r=>{
      if (m==="sequential" || r.baseline_campana===scaling.sequential?.metadata.campana) return r;
      return Object.fromEntries(Object.entries(r).map(([k,v]) =>
        [k,/^(speedup|eficiencia)/.test(k)?null:v]));
    });
  const learn = (m, epoch, key) => mean((main[m]?.training || []).filter(r =>
    +r.epoca===epoch && r.metodo === "durante_entrenamiento"),key);
  const learningDifference = (model, epoch, key) => {
    const reference=learn("sequential",epoch,key), measured=learn(model,epoch,key);
    const difference=reference===null || measured===null ? null : Math.abs(measured-reference);
    return {reference,measured,difference};
  };
  const chartByModel = (parent, title, xLabel, yLabel, build, options={}) =>
    chart(parent,{title,xLabel,yLabel,series:keys.map(m=>implementation(m,build(m))),...options});

  function general(view) {
    const comparison=section(view,"comparacion","Comparación de rendimiento",
      "Experimento A · 10 000 imágenes por época, 30 épocas continuas, 300 000 muestras. El tiempo corresponde al entrenamiento.");
    const repeats=summary("sequential")?.repeticiones;
    comparison.append(el("p","method",`MNIST · 784–128–64–10${repeats ? " · "+repeats+" repeticiones de Sequential" : ""}`));
    const navigation=el("div","section-links");
    for (const [target,title] of [["comparacion","Rendimiento"],["escalabilidad","Escalabilidad"],["aprendizaje","Aprendizaje"],["diferencia","Diferencia numérica"]]) {
      const a=el("a","",title); a.href="#general/"+target; navigation.append(a);
    }
    comparison.prepend(navigation);
    const figures=grid(comparison);
    for (const [title, , yLabel, key, ci, factor, reference] of metricDefs) chart(figures,{
      title,xLabel:"Implementación",yLabel,reference,bars:keys.map(m=>({label:models[m][0],color:models[m][1],...observation(summary(m),key,ci,factor)}))});
    if (!figures.children.length) empty(comparison,"Sin campañas completas de 10 000 imágenes × 30 épocas.");
    table(comparison,["Implementación","Tiempo medio (s)","Mediana (s)","IC95 de la media (s)","Speedup (×)","Eficiencia (%)","Throughput (img/s)"],
      keys.map(m=>{
        const r=summary(m), lo=scaled(r,"tiempo_total_ic95_inferior",.001), hi=scaled(r,"tiempo_total_ic95_superior",.001);
        return [models[m][0],fmt(scaled(r,"tiempo_total_media_ms",.001)),
          fmt(scaled(r,"tiempo_total_mediana_ms",.001)),lo===null?"—":`[${fmt(lo)}, ${fmt(hi)}]`,
          fmt(r?.speedup_media),fmt(scaled(r,"eficiencia_media",100)),fmt(r?.throughput_img_s_media)];
      }));
    comparison.append(el("p","method","P equivale a 1 para Sequential, 4 elementos FP64 por vector AVX2 para CPU SIMD y las lanes físicas declaradas por FPGA. S/P se calcula con la unidad de paralelismo declarada para cada arquitectura."));
    const gpuP=main.gpu?.metadata;
    if (gpuP?.gpu_p) comparison.append(el("p","method",`GPU · P = ${gpuP.gpu_p} · ${gpuP.gpu_p_justificacion}`));
    const scaleView=section(view,"escalabilidad","Escalabilidad",
      `Experimento B · ${scalabilityEpochs} épocas. El eje X usa escala logarítmica de base 10. Cada marcador corresponde a una carga medida. Sequential es la referencia de 1× en cada tamaño. Sus tiempos están en la tabla.`);
    const scaleGrid=grid(scaleView);
    scaleGrid.classList.add("scalability-figures");
    const rows=m=>scalingRows(m).filter(r=>standardSizes.includes(+r.imagenes_por_epoca));
    const hasBaseline=rows("sequential").length>0;
    const series=keys.slice(1).map(m=>implementation(m,rows(m).map(r=>({
      x:+r.imagenes_por_epoca,...observation(r,"speedup_media","speedup_ic95",1),
    })).sort((a,b)=>a.x-b.x)));
    const drawn=chart(scaleGrid,{
      title:"Escalabilidad respecto al tamaño del problema",
      xLabel:"Cantidad de imágenes",yLabel:"Speedup respecto a Sequential (×)",
      series,logX:true,roundedY:true,ticks:standardSizes,
      reference:hasBaseline?1:null,referenceLabel:"Sequential · 1×",
    });
    if (drawn && !series.some(s=>s.values.some(p=>p.y!==null))) scaleGrid.querySelector("figure").append(
      el("p","method scalability-note","Comparación de speedup pendiente de las demás implementaciones."));
    if (!drawn) empty(scaleView);
    const measurements=keys.flatMap(m=>rows(m).map(r=>[
      models[m][0],fmt(r.imagenes_por_epoca),fmt(scaled(r,"tiempo_total_media_ms",.001)),
      fmt(scaled(r,"eficiencia_media",100)),fmt(r.throughput_img_s_media),
    ]));
    if (measurements.length) {
      const details=el("details","scalability-details");
      details.append(el("summary","","Consultar tiempo, eficiencia y throughput por cantidad de imágenes"));
      table(details,["Implementación","Imágenes","Tiempo (s)","Eficiencia (%)","Throughput (img/s)"],measurements);
      scaleView.append(details);
    }
    const learning=section(view,"aprendizaje","Calidad del aprendizaje",
      "MSE y accuracy observados durante el entrenamiento. Los círculos huecos identifican a Sequential, incluso cuando sus valores coinciden con SIMD.");
    const learningGrid=grid(learning);
    const epochs=points.filter(e=>keys.some(m=>learn(m,e,"mse")!==null));
    chartByModel(learningGrid,"Evolución del error cuadrático medio","Época","MSE (adimensional)",m=>epochs.map(x=>({x,y:learn(m,x,"mse")})),{ticks:points});
    chartByModel(learningGrid,"Evolución de la exactitud","Época","Accuracy (%)",m=>epochs.map(x=>({x,y:learn(m,x,"accuracy_pct")})),{ticks:points,axisMax:100});
    chartByModel(learningGrid,"Exactitud según la cantidad de imágenes","Cantidad de imágenes","Accuracy (%)",m=>
      scalingRows(m).map(r=>({x:+r.imagenes_por_epoca,y:numeric(r.accuracy_pct_media)})).sort((a,b)=>a.x-b.x),{axisMax:100});
    chartByModel(learningGrid,"Error cuadrático medio según la cantidad de imágenes","Cantidad de imágenes","MSE (adimensional)",m=>
      scalingRows(m).map(r=>({x:+r.imagenes_por_epoca,y:numeric(r.mse_media)})).sort((a,b)=>a.x-b.x));
    const missing=points.filter(e=>!epochs.includes(e));
    if (missing.length) learning.append(el("p","method",`Puntos de captura sin mediciones de la campaña principal: ${missing.join(", ")}.`));
    const diff=section(view,"diferencia","Diferencia numérica",
      "Sequential aporta la referencia de cada época. Cada curva muestra la diferencia absoluta de la otra implementación. Accuracy se compara en puntos porcentuales.");
    const differences=grid(diff);
    for (const [key,title,unit,axisMax] of [
      ["mse","Diferencia absoluta del MSE respecto a Sequential","Diferencia absoluta del MSE",.00002],
      ["accuracy_pct","Diferencia de exactitud respecto a Sequential","Diferencia absoluta (pp)",.1],
    ]) {
      chartByModel(differences,title,"Época",unit,m=>m==="sequential"?[]:points.map(x=>({
        x,y:learningDifference(m,x,key).difference,
      })),{axisMax,roundedY:true});
    }
    if (!differences.children.length) empty(diff,"La evolución de diferencias requiere campañas compatibles de Sequential y otra implementación.");
    const comparisons=keys.slice(1).flatMap(model=>points.flatMap(epoch=>{
      const mse=learningDifference(model,epoch,"mse");
      const acc=learningDifference(model,epoch,"accuracy_pct");
      if (mse.difference===null && acc.difference===null) return [];
      return [[models[model][0],fmt(epoch),fmt(mse.reference,8),fmt(mse.measured,8),fmt(mse.difference,8),
        fmt(acc.reference,5),fmt(acc.measured,5),fmt(acc.difference,5)]];
    }));
    if (comparisons.length) {
      const details=el("details","scalability-details");
      details.append(el("summary","","Ver valores de Sequential y diferencias por época"));
      table(details,["Implementación","Época","MSE Sequential","MSE implementación","|Δ MSE|",
        "Accuracy Sequential (%)","Accuracy implementación (%)","|Δ accuracy| (pp)"],comparisons);
      diff.append(details);
    }
    const fields=["mae_pesos_final","mae_sesgos_final"];
    const validations=keys.slice(1).flatMap(m=>{
      const item=(data[m]||[]).slice().reverse().find(c=>c.metadata.validacion && isMain(c) && compatible(c) &&
        c.validation?.some(r=>fields.some(k=>numeric(r[k])!==null)));
      return item ? [[models[m][0],...fields.map(k=>fmt(mean(item.validation,k),5))]] : [];
    });
    const gpuFpga=(data.gpu||[]).slice().reverse().find(c=>isMain(c) && compatible(c) && c.validation_gpu_fpga?.length);
    if (gpuFpga) validations.push(["GPU frente a FPGA",...fields.map(k=>fmt(mean(gpuFpga.validation_gpu_fpga,k),5))]);
    if (validations.length) table(diff,["Implementación","MAE pesos","MAE sesgos"],validations);
  }

  const cpuMetrics = [
    ["ciclos_cpu","Ciclos de CPU","ciclos"],["instrucciones","Instrucciones retiradas","instrucciones"],
    ["ipc","IPC","instrucciones/ciclo"],["fallos_cache","Fallos de caché","fallos"],
    ["tasa_fallos_cache_pct","Tasa de fallos de caché","%"],["gflops","Rendimiento aritmético","GFLOP/s"],
    ["ancho_banda_GB_s","Ancho de banda de memoria","GB/s"],["intensidad_flop_byte","Intensidad aritmética","FLOP/byte"],
  ];
  const cpuProfile = (m,key) => mean(main[m]?.profiling || [],key) ??
    mean(main[m]?.contadores || [],key);
  function counterSource(section,campaign) {
    const row=campaign?.contadores?.[0];
    if (row) section.append(el("p","method",`Contadores importados · ${row.fuente} · ${row.alcance_memoria} · ${row.precision}`));
  }
  const profileSignature = row => row?.alcance && row?.pmu && row.cpu !== "" && row.cpu != null
    ? JSON.stringify([row.alcance,row.pmu,String(row.cpu)]) : null;
  const compatibleCpu = (a,b) => profileSignature(a) && profileSignature(a)===profileSignature(b);
  const indicator = (v,unit) => v==null ? "—" : `${fmt(v)} ${unit}`;
  const sizeProfile = (model,key) => scalingRows(model).map(row=>({
    x:+row.imagenes_por_epoca,
    y:mean((scaling[model]?.profiling || []).filter(p=>p.config_id===row.config_id),key) ??
       mean((scaling[model]?.contadores || []).filter(p=>p.config_id===row.config_id),key) ??
       mean((scaling[model]?.rows || []).filter(p=>p.config_id===row.config_id),key),
  })).sort((a,b)=>a.x-b.x);
  const profileTrend = (out,model,title,key,unit) => chart(out,{
    title,xLabel:"Cantidad de imágenes",yLabel:unit,series:[implementation(model,sizeProfile(model,key))],
  });
  function sequential(view) {
    const c=main.sequential;
    const processor=c?.metadata.hardware_host?.["model name"] || "Procesador pendiente de registrar";
    view.append(el("p","method",processor+" · SGD por imagen, FP64, ejecución secuencial."));
    const results=section(view,"resultados","Resultados de Sequential",
      "Las gráficas comparativas están en Métricas generales. Aquí puedes consultar los valores de la referencia.");
    const links=el("div","section-links");
    for (const [target,label] of [["aprendizaje","Calidad del aprendizaje"],["escalabilidad","Escalabilidad"],
      ["diferencia","Diferencia numérica"]]) {
      const link=el("a","",label);
      link.href="#general/"+target;
      links.append(link);
    }
    results.append(links);
    const details=(title,headers,rows)=>{
      const content=el("details","scalability-details");
      content.append(el("summary","",title));
      if (rows.length) table(content,headers,rows);
      else empty(content);
      results.append(content);
    };
    details("Aprendizaje por época",["Época","MSE","Accuracy (%)"],
      points.map(e=>[e,learn("sequential",e,"mse"),learn("sequential",e,"accuracy_pct")])
        .filter(([,mse,acc])=>mse!==null || acc!==null)
        .map(([e,mse,acc])=>[fmt(e),fmt(mse,5),fmt(acc)]));
    details("Escalabilidad de la referencia",["Imágenes","Tiempo (s)","Throughput (img/s)","MSE","Accuracy (%)"],
      scalingRows("sequential").map(r=>[fmt(r.imagenes_por_epoca),fmt(scaled(r,"tiempo_total_media_ms",.001),4),
        fmt(r.throughput_img_s_media),fmt(r.mse_media,5),fmt(r.accuracy_pct_media)]));
    const differences=keys.slice(1).filter(m=>main[m]).flatMap(m=>points.flatMap(e=>{
      const mse=learningDifference(m,e,"mse").difference;
      const acc=learningDifference(m,e,"accuracy_pct").difference;
      return mse===null && acc===null ? [] : [[models[m][0],fmt(e),fmt(mse,5),fmt(acc,5)]];
    }));
    details("Diferencia numérica respecto a Sequential",
      ["Implementación","Época","|Δ MSE|","|Δ accuracy| (pp)"],differences);
    const profile=section(view,"cpu","Perfilado CPU","IPC relaciona instrucciones y ciclos. Los contadores de perf de proceso completo incluyen la preparación y se obtienen aparte del tiempo de entrenamiento.");
    table(profile,["Métrica","Valor medio","Unidad"],cpuMetrics.map(([k,label,unit])=>[label,fmt(cpuProfile("sequential",k)),unit]));
    if (c?.profiling?.length && cpuProfile("sequential","gflops")===null) {
      profile.append(el("p","method","Para recoger GFLOP/s en el P-core compatible, ejecuta make profile-sequential CPU=0 PERF_FP64=1 y actualiza el reporte."));
    }
    if (c?.profiling?.length && ["ancho_banda_GB_s","intensidad_flop_byte"].some(key=>cpuProfile("sequential",key)===null)) {
      profile.append(el("p","method","El ancho de banda y la intensidad de DRAM requieren una medición válida de bytes transferidos."));
    }
    counterSource(profile,c);
    if (!c?.profiling?.length) empty(profile,"Esta campaña aún no tiene un perfil válido. Ejecuta make profile-sequential CPU=0 si esa CPU está disponible y luego make report.");
    const stability=section(view,"estabilidad","Estabilidad de las mediciones",
      "Cada barra corresponde a una repetición de la carga principal.");
    const r=summary("sequential");
    const low=scaled(r,"tiempo_total_ic95_inferior",.001), high=scaled(r,"tiempo_total_ic95_superior",.001);
    metrics(stability,[["Media",indicator(scaled(r,"tiempo_total_media_ms",.001),"s")],
      ["Mediana",indicator(scaled(r,"tiempo_total_mediana_ms",.001),"s")],
      ["Desviación muestral",indicator(scaled(r,"tiempo_total_desviacion_ms",.001),"s")],
      ["IC95",low===null ? "—" : `${fmt(low)}–${fmt(high)} s`],["Repeticiones",fmt(r?.repeticiones)]]);
    const plots=grid(stability);
    chart(plots,{title:"Tiempo de entrenamiento por repetición",xLabel:"Repetición",yLabel:"Tiempo de entrenamiento (s)",
      bars:(c?.rows||[]).map(v=>({label:v.repeticion,y:scaled(v,"tiempo_total_ms",.001),color:models.sequential[1]}))});

  }
  function roofline(view,model) {
    const eligible=model==="gpu"?["sequential","simd","gpu"]:["sequential","simd"];
    const title=model==="gpu"?"Modelo Roofline de CPU y GPU":"Modelo Roofline de CPU";
    const roof=section(view,"roofline",title,
      "La envolvente es min(pico aritmético, ancho de banda × intensidad). Los techos y puntos requieren el mismo alcance de memoria y precisión.");
    const fields=["intensidad_flop_byte","gflops","pico_gflops","pico_GB_s"];
    const entries=eligible.flatMap(k=>(main[k]?.roofline||[]).filter(r=>fields.every(f=>numeric(r[f])>0))
      .map(r=>({k,r})));
    const signatures=[...new Set(entries.map(({r})=>JSON.stringify([r.alcance_memoria,r.precision])))];
    const selected=signatures.find(sig=>entries.some(({k,r})=>k===model &&
      JSON.stringify([r.alcance_memoria,r.precision])===sig && r.alcance_memoria && r.precision));
    const comparable=entries.filter(({r})=>JSON.stringify([r.alcance_memoria,r.precision])===selected);
    if (!comparable.length) {empty(roof,"Pendiente de puntos experimentales y techos compatibles.");return;}
    const intensities=comparable.flatMap(({r})=>[+r.intensidad_flop_byte,r.pico_gflops/r.pico_GB_s]);
    const x0=Math.min(...intensities)/3, x1=Math.max(...intensities)*3;
    const series=[];
    for (const k of eligible) {
      const results=comparable.filter(item=>item.k===k).map(item=>item.r);
      if (!results.length) continue;
      const {pico_gflops:peak,pico_GB_s:bw}=results[0];
      const same=results.filter(r=>+r.pico_gflops===+peak && +r.pico_GB_s===+bw);
      series.push({name:"Techo · "+models[k][0],color:models[k][1],theory:true,
        values:[x0,peak/bw,x1].map(x=>({x,y:Math.min(peak,bw*x)}))});
      series.push({...implementation(k,same.map(r=>({x:+r.intensidad_flop_byte,y:+r.gflops}))),scatter:true});
    }
    chart(roof,{title,xLabel:"Intensidad aritmética (FLOP/byte, log)",
      yLabel:"Rendimiento (GFLOP/s, log)",log:true,series});
  }
  function simd(view) {
    const profile=section(view,"vectorizacion","Vectorización y comportamiento de memoria",
      "Los kernels AVX2 trabajan con cuatro elementos FP64 por vector. La fracción vectorizada requiere distinguir operaciones escalares y empaquetadas. Ciclos, IPC y caché ayudan a interpretar su efecto frente a Sequential.");
    const seqRows=main.sequential?.profiling || [], simdRows=main.simd?.profiling || [];
    const sameScope=compatibleCpu(seqRows[0],simdRows[0]);
    const compare=(m,k)=>{
      if (["ancho_banda_GB_s","intensidad_flop_byte"].includes(k)) {
        const seq=main.sequential?.contadores || [], simd=main.simd?.contadores || [];
        const scope=row=>row && JSON.stringify([row.fuente,row.alcance_memoria,row.precision]);
        return m==="simd" || (scope(seq[0]) && scope(seq[0])===scope(simd[0]))
          ? cpuProfile(m,k) : null;
      }
      return m==="simd" || sameScope ? cpuProfile(m,k) : null;
    };
    const charts=grid(profile);
    for (const [k,title,unit] of [
      ["fraccion_vectorizada_pct","Fracción vectorizada","Vectorización (%)"],
      ["ciclos_cpu","Ciclos de ejecución","Ciclos de CPU"],
      ["instrucciones","Instrucciones retiradas","Instrucciones"],
      ["tasa_fallos_cache_pct","Tasa de fallos de caché","Fallos (%)"],
      ["gflops","Rendimiento aritmético","GFLOP/s"],
    ]) chart(charts,{title,xLabel:"Implementación",yLabel:unit,
      bars:["sequential","simd"].map(m=>({label:models[m][0],color:models[m][1],y:compare(m,k)}))});
    const complementary=cpuMetrics.filter(([k])=>["ipc","fallos_cache","ancho_banda_GB_s","intensidad_flop_byte"].includes(k));
    table(profile,["Métrica","Unidad","Sequential","CPU SIMD"],complementary.map(([k,label,unit])=>
      [label,unit,fmt(compare("sequential",k)),fmt(compare("simd",k))]));
    counterSource(profile,main.simd);
    if (!sameScope) empty(profile,"Comparación CPU pendiente de perfiles con la misma afinidad, PMU y alcance.");
    const plots=grid(profile);
    for (const [key,title,unit] of [["instrucciones","Instrucciones retiradas según imágenes","Instrucciones"],
      ["gflops","Rendimiento aritmético según imágenes","GFLOP/s"],
      ["tasa_fallos_cache_pct","Tasa de fallos de caché según imágenes","Fallos (%)"]])
      chart(plots,{title,xLabel:"Cantidad de imágenes",yLabel:unit,
        series:["sequential","simd"].map(m=>implementation(m,sizeProfile(m,key).map(p=>{
          const first=model=>(scaling[model]?.profiling || []).find(r=>+r.imagenes_por_epoca===p.x);
          return m==="simd" || compatibleCpu(first("sequential"),first("simd")) ? p : {...p,y:null};
        })))});
    roofline(view,"simd");
  }
  function gpu(view) {
    const meta=main.gpu?.metadata || {};
    const kernel=section(view,"kernels","Lanzamiento y ejecución de kernels",
      (meta.gpu_modelo?meta.gpu_modelo+" · ":"")+"OpenCL · kernel train. El tiempo de encolado en el host, la espera y la ejecución describen intervalos distintos.");
    const rows=main.gpu?.kernels || [], counters=main.gpu?.contadores || [];
    counterSource(kernel,main.gpu);
    const plots=grid(kernel), names=[...new Set([...rows,...counters].map(r=>r.kernel))].filter(Boolean);
    for (const [k,title,unit] of [["tiempo_acumulado_s","Tiempo acumulado por kernel","Tiempo (s)"],
      ["lanzamiento_host_us","Costo promedio de lanzamiento","Tiempo (µs/kernel)"],
      ["ocupacion_pct","Ocupación por kernel","Ocupación (%)"]]) {
      chart(plots,{title,xLabel:"Kernel",yLabel:unit,axisMax:k==="ocupacion_pct"?100:undefined,bars:names.map(label=>({
        label,y:mean(rows.filter(r=>r.kernel===label),k) ?? mean(counters.filter(r=>r.kernel===label),k),color:models.gpu[1]
      }))});
    }
    if (!rows.length) empty(kernel,"Ejecuta make profile-gpu para medir los tiempos de OpenCL.");
    if (mean(rows,"ocupacion_pct")===null && mean(counters,"ocupacion_pct")===null) {
      kernel.append(el("p","method","La ocupación se muestra cuando se importa un contador compatible de GPU."));
    }
    table(kernel,["Kernel","Invocaciones","Media (µs)","GB/s","FLOP/byte","GFLOP/s"],names.map(name=>{
      const sample=rows.filter(r=>r.kernel===name);
      return [name,...["lanzamientos","tiempo_promedio_us","ancho_banda_GB_s","intensidad_flop_byte","gflops"]
        .map(k=>fmt(mean(sample,k) ?? mean(counters.filter(r=>r.kernel===name),k)))];
    }));
    const memory=section(view,"memoria","Ocupación y memoria",
      "La ocupación requiere contadores compatibles. En memoria compartida, los bytes útiles y las transferencias explícitas describen alcances distintos del tráfico físico.");
    const fields=[["kernel_s","Ejecución"],["coordinacion_s","Coordinación"],
      ["transferencias_s","Transferencias"],["sincronizacion_otros_s","Sincronización y otros"]];
    const timings=[...(main.gpu?.profiling||[]),...counters].filter(r=>r.intervalos_excluyentes==="1" &&
      numeric(r.tiempo_total_s)>0 && fields.every(([k])=>numeric(r[k])!==null && +r[k]>=0) &&
      Math.abs(fields.reduce((sum,[k])=>sum+ +r[k],0)- +r.tiempo_total_s)<=.001* +r.tiempo_total_s);
    if (timings.length) {
      const figure=el("figure","stacked"), bar=el("div","stacked-bar"), legend=el("ul","legend");
      const colors=["#227e78","#71569a","#aa5429","#536779"];
      figure.append(el("figcaption","","Distribución del tiempo de GPU (%)"));
      fields.forEach(([k,label],i)=>{
        const pct=100*mean(timings.map(r=>({fraction:r[k]/r.tiempo_total_s})),"fraction");
        const segment=el("span");
        segment.style.cssText=`width:${pct}%;background:${colors[i]}`;
        bar.append(segment);
        const item=el("li","",`${label} · ${fmt(pct)} %`);
        item.style.setProperty("--series",colors[i]);
        legend.append(item);
      });
      figure.append(bar,legend);
      memory.append(figure);
    }
    const latency=mean(counters,"latencia_memoria_ns");
    if (latency!==null) metrics(memory,[["Latencia de memoria",indicator(latency,"ns")]]);
    const scale=grid(memory);
    for (const [k,title,unit] of [["overhead_lanzamiento_pct","Sobrecosto relativo de lanzamiento","Overhead (%)"],
      ["gflops","Rendimiento aritmético según imágenes","GFLOP/s"],
      ["ancho_banda_GB_s","Ancho de banda según imágenes","GB/s"]]) profileTrend(scale,"gpu",title,k,unit);
    roofline(view,"gpu");
  }
  function fpga(view) {
    const c=main.fpga, p=c?.profiling || [], recorded=c || scaling.fpga, resource=recorded?.resources?.[0];
    const hw=section(view,"hardware","Hardware y perfil del acelerador",
      "Craft21 coordina la red con pesos en Q20. Los ciclos BUSY describen la actividad del acelerador, que también incluye esperas.");
    metrics(hw,[["Dispositivo",recorded?.metadata.cable],["Lanes",fmt(summary("fpga")?.unidades_paralelas)],
      ["Ciclos totales de Craft21",fmt(mean(p,"ciclos_totales"))],
      ["Actividad BUSY",indicator(mean(p,"utilizacion_acelerador_pct"),"%")]]);
    const phase=section(view,"fases","Costo por fase",
      "Los contadores compatibles del historial se suman por corrida. Esto permite localizar el mayor costo entre carga, propagación y actualización.");
    const phases=["loadx","forward","delta","backward","update"];
    chart(grid(phase),{title:"Ciclos de ejecución por fase del entrenamiento",xLabel:"Fase del entrenamiento",
      yLabel:"Ciclos de reloj",bars:phases.map(k=>({label:k.toUpperCase(),y:mean(p,"ciclos_"+k),color:models.fpga[1]}))});
    if (!p.length) empty(phase,"Sin perfil de una campaña FPGA completa de 10 000 imágenes × 30 épocas.");
    const memory=section(view,"sdram","Memoria SDRAM",
      "LOADX mide la carga efectiva de una imagen y su etiqueta. El ancho de banda usa 785 bytes útiles por muestra. La latencia corresponde a una imagen completa.");
    metrics(memory,[["Ancho de banda útil",indicator(mean(p,"ancho_banda_sdram_MB_s"),"MB/s")],
      ["Tiempo efectivo de carga",indicator(mean(p,"tiempo_carga_imagen_ms"),"ms/img")]]);
    const trend=section(view,"escala","Comportamiento del acelerador según imágenes",
      `Experimento B · ${scalabilityEpochs} épocas. Los ciclos y LOADX se obtienen del mismo historial sin instrumentación adicional.`);
    const plots=grid(trend);
    for (const [key,title,unit] of [["ciclos_por_imagen","Costo promedio de procesamiento por imagen","Ciclos/imagen"],
      ["ancho_banda_sdram_MB_s","Ancho de banda efectivo de SDRAM","MB/s"]]) profileTrend(plots,"fpga",title,key,unit);
    if (!plots.children.length) empty(trend);
    const physical=section(view,"recursos","Recursos físicos",
      "La ocupación se toma del Fitter del SOF registrado en la campaña. Fmax y la frecuencia operativa describen magnitudes distintas.");
    metrics(physical,[["Frecuencia de operación",indicator(scaled(resource,"frecuencia_hz",1e-6),"MHz")],
      ["Fmax de Quartus",indicator(numeric(resource?.fmax_core_mhz),"MHz")]]);
    for (const [name,key] of [["ALM","alm"],["Registros","registros"],["M10K","m10k"],["DSP","dsp"]]) {
      const used=numeric(key==="registros"?resource?.registros:resource?.[key+"_usados"]);
      const total=numeric(resource?.[key+"_disponibles"]);
      const entry=el("div","resource-meter");
      entry.append(el("strong","",name),el("span","",total>0 && used!==null ?
        `${fmt(used)} / ${fmt(total)} · ${fmt(100*used/total)} %` : used===null ? "—" : `${fmt(used)} utilizados`));
      if (total>0 && used!==null) {
        const bar=el("meter"); bar.max=total;bar.value=used;bar.setAttribute("aria-label",name);entry.append(bar);
      }
      physical.append(entry);
    }
    const jtag=section(view,"jtag","Comunicación Virtual JTAG",
      "La carga de MNIST ocurre una vez cuando se necesita. Restauración, configuración y recuperación se miden por corrida fuera del tiempo de entrenamiento.");
    table(jtag,["Operación","Frecuencia","Tiempo (s)"],[
      ["Carga inicial de MNIST","Una vez por carga","mnist_carga"],
      ["Restauración y configuración","Media por repetición","restauracion_y_configuracion"],
      ["Recuperación de resultados","Media por repetición","recuperacion_historial"],
    ].map(([name,count,key])=>{
      const ms=mean((recorded?.jtag||[]).filter(r=>r.etapa===key),"tiempo_ms");
      return [name,count,fmt(ms===null?null:ms/1000)];
    }));
  }

  function learningHero(title) {
    const hero=el("div","problem-hero learning-hero"), copy=el("div","hero-copy");
    copy.append(el("p","eyebrow hero-eyebrow","Aprendizaje automático"),
      el("h2","view-title",title),el("p","hero-description","Una red neuronal aprende a reconocer dígitos de MNIST."));
    const art=el("div","hero-art"), canvas=el("canvas");
    canvas.setAttribute("role","img");
    canvas.setAttribute("aria-label","Red neuronal de cuatro capas con señales que avanzan hacia la salida");
    const top=el("div","art-topline"), toggle=el("button","","Pausar");
    toggle.type="button";
    toggle.setAttribute("aria-pressed","false");
    top.append(el("span","","784 → 128 → 64 → 10"),toggle);
    const caption=el("div","art-caption");
    caption.append(el("span","signal-dot"),el("span","","Propagación de señal"),el("span","illustration-label","Ilustración"));
    art.append(canvas,top,caption);
    hero.append(copy,art);
    const ctx=canvas.getContext("2d");
    if (!ctx) {toggle.hidden=true;return hero;}
    const motion=window.matchMedia("(prefers-reduced-motion: reduce)");
    let randomState = 2026;
    const random = () => { randomState = (randomState * 1664525 + 1013904223) >>> 0; return randomState / 4294967296; };
    const stars = Array.from({length: 130}, () => [random(), random(), random()]);
    let paused=false, visible=false, frame=0, time=0, previous=null;
    let width=0, height=0;
    function line(points, color, lineWidth = 1) {
      ctx.strokeStyle = color; ctx.lineWidth = lineWidth; ctx.beginPath();
      points.forEach(([x, y], i) => i ? ctx.lineTo(x, y) : ctx.moveTo(x, y));
      ctx.stroke();
    }
    function dot(x, y, radius, color) {
      ctx.fillStyle = color; ctx.beginPath(); ctx.arc(x, y, radius, 0, Math.PI * 2); ctx.fill();
    }
    function background() {
      ctx.clearRect(0, 0, width, height);
      ctx.fillStyle = "#101b25"; ctx.fillRect(0, 0, width, height);
      ctx.strokeStyle = "#20303b"; ctx.lineWidth = .5;
      for (let x = 0; x < width; x += 40) { ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, height); ctx.stroke(); }
      for (let y = 0; y < height; y += 40) { ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(width, y); ctx.stroke(); }
      for (const [x, y, size] of stars) dot(x * width, y * height, size * .9 + .2, `rgba(164,186,199,${size * .26 + .1})`);
    }
    function network() {
      const counts = [7, 6, 5, 4];
      const left = width * .13, right = width * .88, center = height * .49;
      const spacing = Math.min(height * .065, 27);
      const layers = counts.map((n, layer) => Array.from({length: n}, (_, i) => [left + (right - left) * layer / 3, center + (i - (n - 1) / 2) * spacing]));
      const phase = (time * .38) % 4;
      for (let l = 0; l < 3; l++) {
        layers[l].forEach((a, i) => layers[l + 1].forEach((b, j) => {
          line([a, b], (i + j) % 3 === 0 ? "#94765d66" : "#41607140", .7);
          const progress = phase - l;
          if (progress >= 0 && progress <= 1 && (i + j) % 3 === 0) {
            const p = (progress + ((i + j) % 4) * .06) % 1;
            const x = a[0] + (b[0] - a[0]) * p, y = a[1] + (b[1] - a[1]) * p;
            dot(x, y, 2.1, "#ecad7e");
          }
        }));
      }
      layers.forEach((nodes, l) => {
        nodes.forEach(([x, y], i) => {
          const active = Math.abs(phase - l) < .45;
          dot(x, y, 7, "#111f2a");
          ctx.strokeStyle = active ? "#edb589" : "#9e8a71";
          ctx.lineWidth = active ? 1.4 : .8; ctx.beginPath(); ctx.arc(x, y, 7, 0, Math.PI * 2); ctx.stroke();
          dot(x, y, 2, active ? "#eab083" : "#72838b");
          if (active && i % 2 === 0) {ctx.strokeStyle = "#d38c5933"; ctx.beginPath(); ctx.arc(x, y, 13, 0, Math.PI * 2); ctx.stroke();}
        });
        ctx.fillStyle = "#93a1a8"; ctx.font = "9px monospace"; ctx.textAlign = "center";
        ctx.fillText(["ENTRADA", "OCULTA 01", "OCULTA 02", "SALIDA"][l], nodes[0][0], height * .85);
        ctx.fillStyle = "#dfac87"; ctx.fillText(["784", "128", "64", "10"][l], nodes[0][0], height * .85 + 16);
      });
    }
    function draw(now) {
      frame=0;
      width=canvas.clientWidth;
      height=canvas.clientHeight;
      if (!width || !height) return;
      const ratio=Math.min(window.devicePixelRatio || 1,2);
      const w=Math.round(width*ratio), h=Math.round(height*ratio);
      if (canvas.width!==w || canvas.height!==h) {canvas.width=w;canvas.height=h;}
      ctx.setTransform(ratio,0,0,ratio,0,0);
      if (previous!==null) time+=Math.min(50,now-previous)/1000;
      previous=now;
      background();
      network();
      if (visible && !paused && !motion.matches && !document.hidden) frame=requestAnimationFrame(draw);
    }
    function sync() {
      if (frame) cancelAnimationFrame(frame);
      previous=null;
      toggle.disabled=motion.matches;
      toggle.textContent=motion.matches?"Sin movimiento":paused?"Reanudar":"Pausar";
      toggle.setAttribute("aria-pressed",String(paused || motion.matches));
      draw(performance.now());
    }
    toggle.addEventListener("click",()=>{paused=!paused;sync();});
    motion.addEventListener("change",sync);
    document.addEventListener("visibilitychange",sync);
    new ResizeObserver(sync).observe(canvas);
    new IntersectionObserver(([entry])=>{visible=entry.isIntersecting;sync();}).observe(canvas);
    return hero;
  }

  const views={general:["Métricas generales",general],sequential:[models.sequential[0],sequential],
    simd:[models.simd[0],simd],gpu:[models.gpu[0],gpu],fpga:[models.fpga[0],fpga]};
  for (const [key,[name,render]] of Object.entries(views)) {
    const view=el("article","report-view");
    view.id=key;
    view.append(learningHero(name));
    render(view);
    $("views").append(view);
  }
  function navigate() {
    const [route,target]=location.hash.slice(1).split("/");
    const key=Object.hasOwn(views,route)?route:"general";
    Object.keys(views).forEach(id=>$(id).hidden=id!==key);
    document.querySelectorAll(".problem-nav a").forEach(a=>{
      if (a.hash==="#"+key) a.setAttribute("aria-current","page");
      else a.removeAttribute("aria-current");
    });
    if (target) $(key+"-"+target)?.scrollIntoView();
    else if (location.hash && Object.hasOwn(views,route)) $(key).scrollIntoView();
  }
  $("print-view").addEventListener("click",()=>window.print());
  $("print-all").addEventListener("click",()=>{
    document.body.classList.add("print-all");
    window.print();
  });
  window.addEventListener("afterprint",()=>document.body.classList.remove("print-all"));
  window.addEventListener("hashchange",navigate);
  navigate();
})();
