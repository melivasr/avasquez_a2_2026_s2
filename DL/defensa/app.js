(() => {
  "use strict";
  const models = {
    sequential: ["Secuencial", "#536779"], simd: ["CPU SIMD", "#71569a"],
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
    if (n !== 0 && (Math.abs(n) >= 1e7 || Math.abs(n) < .001)) {
      const [coefficient,exponent]=n.toExponential(2).split("e");
      const superscript=exponent.replace("+","").replace(/[-0-9]/g,d=>d==="-"?"⁻":"⁰¹²³⁴⁵⁶⁷⁸⁹"[Number(d)]);
      return `${coefficient.replace(".",",")} × 10${superscript}`;
    }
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
  const empty = (parent, text = "Todavía no hay mediciones para esta configuración.") =>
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
  function chart(parent, {title, xLabel, yLabel, series, bars, reference, axisMax, log = false, logX = log, roundedY = false, ticks, referenceLabel, decadeTicks, linearYTicks, ceilingMarks = []}) {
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
    const decadeScale = n => n <= 1 ? n : 1 + Math.log10(n);
    const scale = decadeTicks ? decadeScale : n => log ? Math.log10(n) : n;
    const scaleX = decadeTicks ? decadeScale : logX ? Math.log10 : n => n;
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
    const yTicks = decadeTicks || linearYTicks || Array.from({length:divisions+1},(_,i)=>{
      const value=lower+(upper-lower)*i/divisions;
      return log ? 10**value : value;
    });
    for (const tick of yTicks) {
      line(left,y(tick),right,y(tick),"#e1e6e7");
      if (ceilingMarks.some(mark=>Math.abs(y(tick)-y(mark.value))<11)) continue;
      label(left-8,y(tick)+4,decadeTicks ? String(tick) : fmt(tick),{"text-anchor":"end"});
    }
    line(left,bottom,right,bottom,"#7a8a91");
    line(left,top,left,bottom,"#7a8a91");
    for (const {value,color} of ceilingMarks) {
      label(left-8,y(value)+4,fmt(value),{"text-anchor":"end",fill:color});
    }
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
        label(px,bottom+19,decadeTicks ? String(v) : fmt(v),{"text-anchor":"middle"});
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
    ["Tiempo medio de entrenamiento por implementación","Tiempo de entrenamiento según el tamaño de la carga","Tiempo de entrenamiento (s)","tiempo_total_media_ms","tiempo_total_ic95",.001],
    ["Aceleración respecto a Secuencial","Aceleración según el tamaño de la carga","Speedup (×)","speedup_media","speedup_ic95",1,1],
    ["Eficiencia paralela","Eficiencia paralela según el tamaño de la carga","Eficiencia paralela (%)","eficiencia_media","eficiencia_ic95",100,100],
    ["Tasa de procesamiento de imágenes por implementación","Tasa de procesamiento según el tamaño de la carga","Imágenes procesadas por segundo (img/s)","throughput_img_s_media","throughput_ic95",1],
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
      "En el experimento A, cada implementación entrena durante 30 épocas con 10 000 imágenes por época. Así se compara el tiempo que tarda cada una en procesar 300 000 muestras.");
    const repeats=summary("sequential")?.repeticiones;
    comparison.append(el("p","method",`La red 784–128–64–10 se entrena con MNIST.${repeats ? " La referencia de Secuencial se obtuvo con "+repeats+" repeticiones." : ""}`));
    const navigation=el("div","section-links");
    for (const [target,title] of [["comparacion","Rendimiento"],["escalabilidad","Escalabilidad"],["aprendizaje","Aprendizaje"],["diferencia","Diferencia numérica"]]) {
      const a=el("a","",title); a.href="#general/"+target; navigation.append(a);
    }
    comparison.prepend(navigation);
    const figures=grid(comparison);
    for (const [title, , yLabel, key, ci, factor, reference] of metricDefs) chart(figures,{
      title,xLabel:"Implementación",yLabel,reference,bars:keys.map(m=>({label:models[m][0],color:models[m][1],...observation(summary(m),key,ci,factor)}))});
    if (!figures.children.length) empty(comparison,"Todavía no hay mediciones completas para 10 000 imágenes y 30 épocas.");
    table(comparison,["Implementación","Tiempo medio (s)","Mediana (s)","IC95 de la media (s)","Speedup (×)","Eficiencia (%)","Throughput (img/s)"],
      keys.map(m=>{
        const r=summary(m), lo=scaled(r,"tiempo_total_ic95_inferior",.001), hi=scaled(r,"tiempo_total_ic95_superior",.001);
        return [models[m][0],fmt(scaled(r,"tiempo_total_media_ms",.001)),
          fmt(scaled(r,"tiempo_total_mediana_ms",.001)),lo===null?"—":`[${fmt(lo)}, ${fmt(hi)}]`,
          fmt(r?.speedup_media),fmt(scaled(r,"eficiencia_media",100)),fmt(r?.throughput_img_s_media)];
      }));
    table(comparison,["Implementación","Tiempo perfilado (s)","Speedup (×)","GFLOP/s","GB/s","FLOP/byte"],
      ["sequential","simd","gpu"].map(m=>{
        const rows=m==="gpu" ? main.gpu?.end_to_end || [] : main[m]?.profiling || [];
        const gflops=mean(rows,"gflops");
        return [models[m][0],fmt(mean(rows,"intervalo_s")),fmt(summary(m)?.speedup_media),
          m==="gpu" && gflops!==null ? fmt(gflops)+" (estimado)" : fmt(gflops),
          fmt(mean(rows,"ancho_banda_GB_s")),fmt(mean(rows,"intensidad_flop_byte"))];
      }));
    comparison.append(el("p","method","En CPU y GPU, el programa cronometra el entrenamiento desde la computadora. En FPGA, se leen los ciclos de Craft21 por Virtual JTAG y se dividen entre la frecuencia de la placa. El speedup compara cada tiempo medio con el de Secuencial, y el throughput indica cuántas imágenes se procesan por segundo."));
    comparison.append(el("p","method","En la tabla de perfilado, perf stat lee los contadores IMC (del controlador de memoria integrado) para medir el tráfico de toda la DRAM del sistema. Los GFLOP/s y los GB/s se calculan dividiendo las operaciones y los bytes por el tiempo perfilado. La intensidad aritmética indica cuántos FLOPs corresponden a cada byte."));
    const analyticalModels=["sequential","simd","gpu"].filter(m=>main[m]?.analitico?.length);
    if (analyticalModels.length) table(comparison,["Modelo analítico","Bytes lógicos leídos","Bytes lógicos escritos","FLOP/byte lógico"],
      analyticalModels.map(m=>{
        const rows=main[m].analitico;
        return [models[m][0],fmt(mean(rows,"bytes_lectura_logicos")),fmt(mean(rows,"bytes_escritura_logicos")),
          fmt(mean(rows,"intensidad_logica_flop_byte"),5)];
      }));
    if (analyticalModels.length)
      comparison.append(el("p","method","El modelo analítico cuenta las lecturas y escrituras que aparecen en el código. Para ver los bytes que llegaron a DRAM, consulta la tabla de perfilado."));
    comparison.append(el("p","method","La eficiencia se calcula dividiendo el speedup entre las unidades de paralelismo de cada implementación. Secuencial usa 1, CPU SIMD usa los 4 elementos FP64 de un vector AVX2 y FPGA usa el número de lanes del acelerador."));
    const gpuP=main.gpu?.metadata;
    if (gpuP?.gpu_p) comparison.append(el("p","method",`Para GPU se usan ${gpuP.gpu_p} unidades de paralelismo (${gpuP.gpu_p_justificacion}).`));
    const scaleView=section(view,"escalabilidad","Escalabilidad",
      `El experimento B mantiene ${scalabilityEpochs} épocas y varía la cantidad de imágenes. Cada punto representa un tamaño medido en una escala logarítmica. El speedup se calcula respecto al tiempo de Secuencial para ese mismo tamaño.`);
    const scaleGrid=grid(scaleView);
    scaleGrid.classList.add("scalability-figures");
    const rows=m=>scalingRows(m).filter(r=>standardSizes.includes(+r.imagenes_por_epoca));
    const hasBaseline=rows("sequential").length>0;
    const series=keys.slice(1).map(m=>implementation(m,rows(m).map(r=>({
      x:+r.imagenes_por_epoca,...observation(r,"speedup_media","speedup_ic95",1),
    })).sort((a,b)=>a.x-b.x)));
    const drawn=chart(scaleGrid,{
      title:"Aceleración según la cantidad de imágenes",
      xLabel:"Cantidad de imágenes",yLabel:"Speedup respecto a Secuencial (×)",
      series,logX:true,roundedY:true,ticks:standardSizes,
      reference:hasBaseline?1:null,referenceLabel:"Secuencial · 1×",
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
      "Las curvas muestran cómo cambian el error cuadrático medio y la exactitud durante el entrenamiento y con distintos tamaños de carga. Los círculos huecos ayudan a identificar las mediciones de Secuencial cuando coinciden con otra curva.");
    const learningGrid=grid(learning);
    const epochs=points.filter(e=>keys.some(m=>learn(m,e,"mse")!==null));
    chartByModel(learningGrid,"Error cuadrático medio por época","Época","MSE (adimensional)",m=>epochs.map(x=>({x,y:learn(m,x,"mse")})),{ticks:points});
    chartByModel(learningGrid,"Exactitud por época","Época","Accuracy (%)",m=>epochs.map(x=>({x,y:learn(m,x,"accuracy_pct")})),{ticks:points,axisMax:100});
    chartByModel(learningGrid,"Exactitud final según la cantidad de imágenes","Cantidad de imágenes","Accuracy (%)",m=>
      scalingRows(m).map(r=>({x:+r.imagenes_por_epoca,y:numeric(r.accuracy_pct_media)})).sort((a,b)=>a.x-b.x),{axisMax:100});
    chartByModel(learningGrid,"Error cuadrático medio final según la cantidad de imágenes","Cantidad de imágenes","MSE (adimensional)",m=>
      scalingRows(m).map(r=>({x:+r.imagenes_por_epoca,y:numeric(r.mse_media)})).sort((a,b)=>a.x-b.x));
    const missing=points.filter(e=>!epochs.includes(e));
    if (missing.length) learning.append(el("p","method",`Faltan mediciones para estas épocas: ${missing.join(", ")}.`));
    const diff=section(view,"diferencia","Diferencia numérica",
      "Cada curva indica cuánto se aparta una implementación de Secuencial en la misma época. La diferencia de exactitud se expresa en puntos porcentuales.");
    const differences=grid(diff);
    for (const [key,title,unit,axisMax] of [
      ["mse","Diferencia absoluta de MSE respecto a Secuencial","Diferencia absoluta del MSE",.00002],
      ["accuracy_pct","Diferencia absoluta de exactitud respecto a Secuencial","Diferencia absoluta (pp)",.1],
    ]) {
      chartByModel(differences,title,"Época",unit,m=>m==="sequential"?[]:points.map(x=>({
        x,y:learningDifference(m,x,key).difference,
      })),{axisMax,roundedY:true});
    }
    if (!differences.children.length) empty(diff,"La diferencia por época estará disponible cuando haya mediciones compatibles de Secuencial y otra implementación.");
    const comparisons=keys.slice(1).flatMap(model=>points.flatMap(epoch=>{
      const mse=learningDifference(model,epoch,"mse");
      const acc=learningDifference(model,epoch,"accuracy_pct");
      if (mse.difference===null && acc.difference===null) return [];
      return [[models[model][0],fmt(epoch),fmt(mse.reference,8),fmt(mse.measured,8),fmt(mse.difference,8),
        fmt(acc.reference,5),fmt(acc.measured,5),fmt(acc.difference,5)]];
    }));
    if (comparisons.length) {
      const details=el("details","scalability-details");
      details.append(el("summary","","Ver valores de Secuencial y diferencias por época"));
      table(details,["Implementación","Época","MSE Secuencial","MSE implementación","|Δ MSE|",
        "Accuracy Secuencial (%)","Accuracy implementación (%)","|Δ accuracy| (pp)"],comparisons);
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
    ["ciclos_cpu","Ciclos de CPU","ciclos"],["instrucciones","Instrucciones completadas","instrucciones"],
    ["ipc","IPC","instrucciones/ciclo"],["fallos_cache","Fallos de caché","fallos"],
    ["tasa_fallos_cache_pct","Tasa de fallos de caché","%"],["gflops","Rendimiento aritmético","GFLOP/s"],
    ["ancho_banda_GB_s","Ancho de banda de memoria","GB/s"],["intensidad_flop_byte","Intensidad aritmética","FLOP/byte"],
  ];
  const cpuProfile = (m,key) => mean(main[m]?.profiling || [],key) ??
    mean(main[m]?.contadores || [],key);
  function counterSource(section,campaign) {
    const row=campaign?.contadores?.[0];
    if (row) section.append(el("p","method",`Los contadores provienen de ${row.fuente}. La captura corresponde a ${row.alcance_memoria}, con operaciones en ${row.precision}.`));
  }
  function profileSignature(row) {
    if (row?.cpu == null || row.cpu === "") return null;
    // Los perfiles principales de CPU registran duración de perf y usan cpu_core.
    const processProfile = row.alcance_temporal === "proceso completo (ventana perf IMC)" &&
      numeric(row.duracion_perf_ns) > 0;
    const scope = row.alcance || (processProfile ? "proceso" : null);
    const pmu = row.pmu || (processProfile ? "cpu_core" : null);
    return scope && pmu ? JSON.stringify([scope, pmu, String(row.cpu)]) : null;
  }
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
    const processor=c?.metadata.hardware_host?.["model name"] || "Secuencial";
    view.append(el("p","method","El entrenamiento se ejecuta en "+processor+". SGD procesa una imagen a la vez y actualiza los pesos en FP64."));
    const results=section(view,"resultados","Resultados de Secuencial",
      "Esta versión sirve de referencia para calcular el speedup y comparar los resultados numéricos. En Métricas generales puedes ver la comparación entre implementaciones.");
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
    details("Diferencia numérica respecto a Secuencial",
      ["Implementación","Época","|Δ MSE|","|Δ accuracy| (pp)"],differences);
    const profile=section(view,"cpu","Perfilado CPU","perf mide las instrucciones, los ciclos y los eventos de caché durante todo el proceso, incluida la preparación. El IPC es el promedio de instrucciones completadas por ciclo. El programa mide por separado cuánto tarda el entrenamiento.");
    const sequentialMetrics=cpuMetrics.filter(([key])=>key!=="gflops" && key!=="intensidad_flop_byte");
    table(profile,["Métrica","Valor medio","Unidad"],sequentialMetrics.map(([k,label,unit])=>[label,fmt(cpuProfile("sequential",k)),unit]));
    if (!c?.roofline?.length)
      profile.append(el("p","method","Secuencial aparecerá en el Roofline de CPU cuando estén disponibles las operaciones FP64, los bytes medidos por el IMC (controlador de memoria integrado) y los techos compatibles para 10 000 imágenes y 30 épocas."));
    if (c?.profiling?.length && cpuProfile("sequential","gflops")===null) {
      profile.append(el("p","method","El perfil actual no incluye los contadores FP64 necesarios para calcular los GFLOP/s."));
    }
    if (c?.profiling?.length && ["ancho_banda_GB_s","intensidad_flop_byte"].some(key=>cpuProfile("sequential",key)===null)) {
      profile.append(el("p","method","Faltan bytes de DRAM válidos para calcular el ancho de banda y la intensidad aritmética."));
    }
    counterSource(profile,c);
    if (!c?.profiling?.length) empty(profile,"Todavía no hay un perfil de CPU registrado para estas mediciones.");
    const stability=section(view,"estabilidad","Estabilidad de las mediciones",
      "La línea muestra los tiempos en el orden en que se hicieron las corridas. La media resume cuánto tardaron en promedio y el intervalo de confianza indica la precisión de esa media.");
    const r=summary("sequential");
    const low=scaled(r,"tiempo_total_ic95_inferior",.001), high=scaled(r,"tiempo_total_ic95_superior",.001);
    metrics(stability,[["Media",indicator(scaled(r,"tiempo_total_media_ms",.001),"s")],
      ["Mediana",indicator(scaled(r,"tiempo_total_mediana_ms",.001),"s")],
      ["Desviación muestral",indicator(scaled(r,"tiempo_total_desviacion_ms",.001),"s")],
      ["IC95",low===null ? "—" : `${fmt(low)}–${fmt(high)} s`],["Repeticiones",fmt(r?.repeticiones)]]);
    const plots=grid(stability);
    chart(plots,{title:"Tiempo de entrenamiento secuencial por repetición",xLabel:"Repetición",yLabel:"Tiempo de entrenamiento (s)",
      series:[{...implementation("sequential",(c?.rows||[])
        .map(row=>({x:+row.repeticion,y:scaled(row,"tiempo_total_ms",.001)}))
        .sort((a,b)=>a.x-b.x)),baseline:false}]});

  }
  function roofline(view,model) {
    const eligible=model==="gpu"?["gpu"]:["sequential","simd"];
    const title=model==="gpu"?"Modelo Roofline de GPU":"Modelo Roofline de CPU";
    const roof=section(view,"roofline",title,
      "Para cada intensidad, el modelo toma el menor de dos límites: el pico de cómputo y el ancho de banda pico multiplicado por la intensidad. Los puntos y los techos se comparan con la misma precisión y el mismo alcance de memoria.");
    const fields=["intensidad_flop_byte","gflops","pico_gflops","pico_GB_s"];
    const entries=eligible.flatMap(k=>(main[k]?.roofline||[]).filter(r=>fields.every(f=>numeric(r[f])>0))
      .map(r=>({k,r})));
    const signatures=[...new Set(entries.map(({r})=>JSON.stringify([r.alcance_memoria,r.precision,r.nivel_memoria || "DRAM"])))];
    const selected=signatures.find(sig=>entries.some(({k,r})=>k===model &&
      JSON.stringify([r.alcance_memoria,r.precision,r.nivel_memoria || "DRAM"])===sig && r.alcance_memoria && r.precision)) ?? signatures[0];
    const comparable=entries.filter(({r})=>JSON.stringify([r.alcance_memoria,r.precision,r.nivel_memoria || "DRAM"])===selected);
    if (!comparable.length) {empty(roof,"La gráfica estará disponible cuando haya puntos medidos y techos compatibles.");return;}
    if (comparable[0].r.alcance_memoria==="DRAM sistema") {
      roof.append(el("p","method","Los contadores IMC (del controlador de memoria integrado) miden todos los bytes físicos que pasan por la DRAM del sistema durante cada corrida."));
      if (model==="gpu") {
        roof.append(el("p","method","Cada punto corresponde a una corrida. Para calcularlo se usan los FLOPs estimados de train, el tiempo de la corrida completa y el tráfico total de DRAM medido en ese intervalo."));
      }
    }
    const intensities=comparable.flatMap(({r})=>[+r.intensidad_flop_byte,r.pico_gflops/r.pico_GB_s]);
    const gpu = model === "gpu";
    const decades = max => Array.from({length:Math.max(3,Math.ceil(Math.log10(max)))+2},
      (_,i)=>i===0 ? 0 : 10**(i-1));
    const xTicks = gpu ? decades(Math.max(...intensities)) : null;
    const yTicks = gpu ? decades(Math.max(...comparable.flatMap(({r})=>[+r.gflops,+r.pico_gflops]))) : null;
    const xMax=gpu ? xTicks.at(-1) : Math.max(...intensities)*1.1;
    const series=[];
    for (const k of eligible) {
      const results=comparable.filter(item=>item.k===k).map(item=>item.r);
      if (!results.length) continue;
      const {pico_gflops:peak,pico_GB_s:bw}=results[0];
      const same=results.filter(r=>+r.pico_gflops===+peak && +r.pico_GB_s===+bw);
      const bend = peak/bw;
      series.push({name:"Techo · "+models[k][0],color:models[k][1],theory:true,
        values:[0,bend,xMax].map(x=>({x,y:Math.min(peak,bw*x)}))});
      series.push({...implementation(k,same.map(r=>({x:+r.intensidad_flop_byte,y:+r.gflops}))),scatter:true});
    }
    if (gpu) roof.append(el("p","method","Los ejes son lineales de 0 a 1 y logarítmicos a partir de 1."));
    const ceilingMarks = eligible.flatMap(k=>{
      const first = comparable.find(item=>item.k===k);
      return first ? [{value:+first.r.pico_gflops,color:models[k][1]}] : [];
    });
    const linearYTicks = model==="simd" ? [0,10,100] : null;
    chart(grid(roof),{title,xLabel:"Intensidad aritmética (FLOP/byte)",
      yLabel:"Rendimiento (GFLOP/s)",ticks:xTicks || Array.from({length:5},(_,i)=>xMax*i/4),
      decadeTicks:yTicks,linearYTicks,axisMax:(yTicks || linearYTicks)?.at(-1),
      ceilingMarks,series});
    const diagnostic=comparable.filter(({r})=>numeric(r.eficiencia_roofline_pct)!==null);
    if (diagnostic.length) roof.append(el("p","method","Memory bound y Compute bound indican qué techo es menor para la intensidad de cada corrida. Para confirmar qué limita el entrenamiento hacen falta mediciones adicionales."));
    if (diagnostic.length) {
      const container=el("details","scalability-details");
      container.append(el("summary","","Ver eficiencia Roofline por repetición"));
      roof.append(container);
      table(container,["Implementación","Repetición","Transición (FLOP/byte)","Intensidad aritmética (FLOP/byte)","Región predicha","Eficiencia (%)"],
        diagnostic.map(({k,r})=>[models[k][0],r.repeticion_perfil,fmt(r.punto_transicion),fmt(r.intensidad_flop_byte),
          r.region_roofline,fmt(r.eficiencia_roofline_pct)]));
    }
  }
  function simd(view) {
    const profile=section(view,"vectorizacion","Vectorización y comportamiento de memoria",
      "Con AVX2, una instrucción puede operar sobre cuatro valores FP64 a la vez. Los contadores de perf permiten calcular qué proporción del trabajo fue vectorial y comparar los ciclos, el IPC y los fallos de caché con Secuencial.");
    const seqRows=main.sequential?.profiling || [], simdRows=main.simd?.profiling || [];
    const sameScope=compatibleCpu(seqRows[0],simdRows[0]);
    const compare=(m,k)=>{
      if (["ancho_banda_GB_s","intensidad_flop_byte"].includes(k)) {
        const sample=model=>[...(main[model]?.profiling || []),...(main[model]?.contadores || [])]
          .find(row=>numeric(row[k])!==null && row.alcance_memoria);
        const scope=row=>row && JSON.stringify([row.fuente_memoria || row.fuente,row.alcance_memoria,
          row.nivel_memoria || "DRAM",row.precision]);
        const seq=scope(sample("sequential")), simd=scope(sample("simd"));
        return m==="simd" || (seq && seq===simd)
          ? cpuProfile(m,k) : null;
      }
      return m==="simd" || sameScope ? cpuProfile(m,k) : null;
    };
    const charts=grid(profile);
    for (const [k,title,unit] of [
      ["fraccion_vectorizada_pct","Fracción vectorizada","Vectorización (%)"],
      ["ciclos_cpu","Ciclos de ejecución","Ciclos de CPU"],
      ["instrucciones","Instrucciones completadas","Instrucciones"],
      ["tasa_fallos_cache_pct","Tasa de fallos de caché","Fallos (%)"],
      ["gflops","Rendimiento aritmético","GFLOP/s"],
    ]) chart(charts,{title,xLabel:"Implementación",yLabel:unit,
      bars:["sequential","simd"].map(m=>({label:models[m][0],color:models[m][1],y:compare(m,k)}))});
    const complementary=cpuMetrics.filter(([k])=>["ipc","fallos_cache","ancho_banda_GB_s","intensidad_flop_byte"].includes(k));
    table(profile,["Métrica","Unidad","Secuencial","CPU SIMD"],complementary.map(([k,label,unit])=>
      [label,unit,fmt(compare("sequential",k)),fmt(compare("simd",k))]));
    counterSource(profile,main.simd);
    profile.append(el("p","method","perf stat registra los ciclos, las instrucciones, las operaciones FP64 y los eventos de caché. Los contadores IMC (del controlador de memoria integrado) miden el tráfico físico de DRAM del sistema."));
    const plots=grid(profile);
    for (const [key,title,unit] of [["instrucciones","Instrucciones completadas según la cantidad de imágenes","Instrucciones"],
      ["gflops","Rendimiento aritmético según la cantidad de imágenes","GFLOP/s"],
      ["tasa_fallos_cache_pct","Tasa de fallos de caché según la cantidad de imágenes","Fallos (%)"]])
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
      (meta.gpu_modelo?meta.gpu_modelo+" · ":"")+"Los eventos de OpenCL miden cuánto tarda train en ejecutarse en la GPU. Por separado, el cronómetro del host mide cuánto tarda en enviar cada lanzamiento a la cola.");
    const rows=main.gpu?.kernels || [], counters=main.gpu?.contadores || [];
    counterSource(kernel,main.gpu);
    const plots=grid(kernel), names=[...new Set([...rows,...counters].map(r=>r.kernel))].filter(Boolean);
    for (const [k,title,unit] of [["tiempo_acumulado_s","Tiempo acumulado de ejecución por kernel","Tiempo (s)"],
      ["lanzamiento_host_us","Tiempo medio de envío del kernel a la cola","Tiempo (µs/kernel)"],
      ["ocupacion_pct","Ocupación de la GPU por kernel","Ocupación (%)"]]) {
      chart(plots,{title,xLabel:"Kernel",yLabel:unit,axisMax:k==="ocupacion_pct"?100:undefined,bars:names.map(label=>({
        label,y:mean(rows.filter(r=>r.kernel===label),k) ?? mean(counters.filter(r=>r.kernel===label),k),color:models.gpu[1]
      }))});
    }
    if (!rows.length) empty(kernel,"Todavía no hay tiempos de ejecución OpenCL para estas mediciones.");
    const memoryColumns=[["ancho_banda_GB_s","GB/s"],["intensidad_flop_byte","FLOP/byte"]]
      .filter(([key])=>[...rows,...counters].some(r=>r.kernel && numeric(r[key])!==null));
    table(kernel,["Kernel","Invocaciones por corrida","Tiempo medio por invocación (µs)",...memoryColumns.map(([,label])=>label),"GFLOP/s"],names.map(name=>{
      const sample=rows.filter(r=>r.kernel===name);
      const measured=counters.filter(r=>r.kernel===name);
      const gflops=mean(measured,"gflops") ?? mean(sample,"gflops");
      const estimate=mean(sample,"gflops_estimados");
      return [name,...["lanzamientos","tiempo_promedio_us",...memoryColumns.map(([key])=>key)]
        .map(k=>fmt(mean(sample,k) ?? mean(measured,k))),
        gflops===null && estimate!==null ? fmt(estimate)+" (estimado)" : fmt(gflops)];
    }));
    if (rows.length) {
      kernel.append(el("p","method","Para cada corrida, se divide el tiempo acumulado del kernel entre el número de invocaciones. La tabla muestra el promedio de esos valores entre las repeticiones."));
    }
    if (mean(rows,"gflops_estimados")!==null) {
      kernel.append(el("p","method","Los GFLOP/s se estiman a partir de las operaciones del código de train y del tiempo que tarda en ejecutarse."));
    }
    const logical=main.gpu?.analitico || [];
    if (logical.length) table(kernel,["Modelo analítico de train","Bytes leídos","Bytes escritos","FLOP/byte lógico"],
      [["Memoria global OpenCL",fmt(mean(logical,"bytes_lectura_logicos")),fmt(mean(logical,"bytes_escritura_logicos")),
        fmt(mean(logical,"intensidad_logica_flop_byte"))]]);
    const memory=section(view,"memoria","Ocupación y memoria",
      "perf stat lee los contadores IMC (del controlador de memoria integrado) para medir el tráfico físico de DRAM de todo el sistema. Los bytes que usa el kernel y las transferencias explícitas describen el trabajo a otros niveles.");
    const endToEnd=main.gpu?.end_to_end || [];
    if (endToEnd.length) {
      table(memory,["Alcance","Tiempo (s)","GFLOP/s estimados","GB/s","FLOP/byte estimados"],
        [["GPU end-to-end · DRAM del sistema",...["intervalo_s","gflops","ancho_banda_GB_s","intensidad_flop_byte"]
          .map(key=>fmt(mean(endToEnd,key)))]]);
    }
    const fields=[["kernel_s","Ejecución"],["coordinacion_s","Coordinación"],
      ["transferencias_s","Transferencias"],["sincronizacion_otros_s","Sincronización y otros"]];
    const timings=[...(main.gpu?.profiling||[]),...counters].filter(r=>r.intervalos_excluyentes==="1" &&
      numeric(r.tiempo_total_s)>0 && fields.every(([k])=>numeric(r[k])!==null && +r[k]>=0) &&
      Math.abs(fields.reduce((sum,[k])=>sum+ +r[k],0)- +r.tiempo_total_s)<=.001* +r.tiempo_total_s);
    if (timings.length) {
      const figure=el("figure","stacked"), bar=el("div","stacked-bar"), legend=el("ul","legend");
      const colors=["#227e78","#71569a","#aa5429","#536779"];
      figure.append(el("figcaption","","Distribución porcentual del tiempo de GPU"));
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
    for (const [k,title,unit] of [["overhead_lanzamiento_pct","Porcentaje del tiempo dedicado a enviar kernels","Overhead (%)"],
      ["gflops","Rendimiento aritmético según la cantidad de imágenes","GFLOP/s"],
      ["ancho_banda_GB_s","Ancho de banda de memoria según la cantidad de imágenes","GB/s"]]) profileTrend(scale,"gpu",title,k,unit);
    roofline(view,"gpu");
  }
  function fpga(view) {
    const c=main.fpga, p=c?.profiling || [], recorded=c || scaling.fpga, resource=recorded?.resources?.[0];
    const hw=section(view,"hardware","Hardware y perfil del acelerador",
      "El entrenamiento se ejecuta en la placa DE1-SoC con pesos en punto fijo Q20. Craft21 cuenta los ciclos de entrenamiento y el tiempo se obtiene al dividir esos ciclos entre la frecuencia de operación. El contador BUSY incluye los ciclos de trabajo y de espera del acelerador.");
    metrics(hw,[["Dispositivo","DE1-SoC · Altera Cyclone V 5CSEMA5F31C6N"],["Lanes",fmt(summary("fpga")?.unidades_paralelas)],
      ["Ciclos totales de Craft21",fmt(mean(p,"ciclos_totales"))],
      ["Actividad BUSY",indicator(mean(p,"utilizacion_acelerador_pct"),"%")]]);
    const phase=section(view,"fases","Costo por fase",
      "La gráfica muestra cuántos ciclos se dedican a cada fase del entrenamiento. Cada barra es el promedio entre corridas del total de ciclos de esa fase.");
    const phases=["loadx","forward","delta","backward","update"];
    chart(grid(phase),{title:"Ciclos de reloj por fase del entrenamiento en FPGA",xLabel:"Fase del entrenamiento",
      yLabel:"Ciclos de reloj",bars:phases.map(k=>({label:k.toUpperCase(),y:mean(p,"ciclos_"+k),color:models.fpga[1]}))});
    if (!p.length) empty(phase,"Todavía no hay un perfil completo de FPGA para 10 000 imágenes y 30 épocas.");
    const memory=section(view,"sdram","Memoria SDRAM",
      "Durante el entrenamiento, LOADX lee de la SDRAM la imagen y su etiqueta, que ya están cargadas en la placa. El ancho de banda útil se calcula a partir de los 785 bytes por muestra y el tiempo que toma leerlos.");
    metrics(memory,[["Ancho de banda útil",indicator(mean(p,"ancho_banda_sdram_MB_s"),"MB/s")],
      ["Tiempo efectivo de carga",indicator(mean(p,"tiempo_carga_imagen_ms"),"ms/img")]]);
    const trend=section(view,"escala","Comportamiento del acelerador según imágenes",
      `En el experimento B cambia la cantidad de imágenes y se mantienen ${scalabilityEpochs} épocas. Los ciclos por imagen y el ancho de banda de LOADX se calculan con el historial de cada corrida en la FPGA.`);
    const plots=grid(trend);
    for (const [key,title,unit] of [["ciclos_por_imagen","Ciclos medios de procesamiento por imagen en FPGA","Ciclos/imagen"],
      ["ancho_banda_sdram_MB_s","Ancho de banda efectivo de SDRAM según la carga","MB/s"]]) profileTrend(plots,"fpga",title,key,unit);
    if (!plots.children.length) empty(trend);
    const physical=section(view,"recursos","Recursos físicos",
      "La frecuencia de operación es la velocidad del reloj durante las pruebas. Fmax es la frecuencia máxima estimada por el análisis de temporización de Quartus.");
    physical.append(el("p","method",
      "Los ALM son módulos de lógica programable. Los registros guardan bits entre ciclos. Los M10K son bloques dedicados de memoria interna. Los DSP son bloques especializados en operaciones aritméticas, como multiplicar y acumular."));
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
      "La computadora usa quartus_stp y un script Tcl para comunicarse con la placa. El total suma los tiempos registrados de carga, comprobación, configuración y recuperación. El tiempo de entrenamiento se mide por separado.");
    const jtagRows=recorded?.jtag || [];
    const jtagOperations=[
      ["Carga inicial de MNIST","Una vez por carga","mnist_carga"],
      ["Comprobación de datos MNIST","Media por comprobación","mnist_verificación"],
      ["Restauración y configuración","Media por repetición","restauracion_y_configuracion"],
      ["Recuperación de parámetros","Media por recuperación","recuperacion_parametros"],
    ];
    let totalJtagMs=jtagRows.filter(row=>row.etapa==="recuperacion_historial")
      .reduce((total,row)=>total+Math.max(0,numeric(row.tiempo_ms) ?? 0),0);
    const jtagTableRows=jtagOperations.flatMap(([name,count,key])=>{
      const times=jtagRows.filter(row=>row.etapa===key).map(row=>numeric(row.tiempo_ms))
        .filter(ms=>ms!==null && ms>=0);
      if (!times.length) return [];
      const sum=times.reduce((total,ms)=>total+ms,0);
      totalJtagMs+=sum;
      return [[name,count,fmt(sum/times.length/1000)]];
    });
    if (jtagTableRows.length) {
      jtagTableRows.push(["Tiempo total de comunicación","Acumulado de las mediciones",fmt(totalJtagMs/1000)]);
      table(jtag,["Operación","Frecuencia","Tiempo (s)"],jtagTableRows);
    } else {
      empty(jtag,"Todavía no hay tiempos de comunicación registrados.");
    }
  }

  function learningHero(title) {
    const hero=el("div","problem-hero learning-hero"), copy=el("div","hero-copy");
    copy.append(el("p","eyebrow hero-eyebrow","Aprendizaje automático"),
      el("h2","view-title",title),el("p","hero-description","El experimento compara cuatro formas de entrenar la misma red neuronal para reconocer dígitos manuscritos de MNIST."));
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
