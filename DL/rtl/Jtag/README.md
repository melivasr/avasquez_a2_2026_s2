# Virtual JTAG 

La implementación está basada en [GuiaJtag](https://github.com/Abner2111/GuiaJtag/tree/master),
el ejemplo de Virtual JTAG de **Abner Arroyo**. La [Guía Virtual JTAG](Gu%C3%ADa%20Virtual%20JTAG.pdf)
se conserva como referencia. El módulo de conexión original del ejemplo
se basó en el trabajo de [xharrym](https://github.com/xharrym/tk_jtag/blob/master/connect.v).

- `jtag.sv` adapta el patrón Capture-DR y Shift-DR para
  publicar el resultado de Craft21 usando el IP `sld_virtual_jtag` de Quartus.
- `leer_resultados_jtag.tcl` adapta la secuencia de `form.tcl` a un lector
  sin interfaz gráfica con `quartus_stp`.

