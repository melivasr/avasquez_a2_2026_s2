// Recibe y devuelve bloques por JTAG usando el buffer compartido.
module connect_bloques (
    input  logic tck, tdi, reset, habilitado, leer,
    input  logic capturar, desplazar, actualizar,
    input  logic libre, pendiente, fallo,
    output wire tdo, aceptar,
    output logic bloque_leer,
    output logic [6:0] cantidad,
    output wire [5:0] buffer_addr,
    output wire buffer_we, buffer_re,
    output wire [31:0] buffer_wdata,
    input  logic [31:0] buffer_rdata
);
    localparam MAX_BITS = 2080; // Cabecera de 32 bits y hasta 64 palabras.
    logic [11:0] bits_in, bits_out;
    // Los primeros 32 bits son la cabecera. A partir de ahí, cada grupo es una palabra.
    wire [6:0] grupo_in = bits_in[11:5];
    wire [6:0] grupo_out = bits_out[11:5];
    logic [31:0] cabecera_in, cabecera_out;
    logic [31:0] palabra_in;
    logic [15:0] id;
    logic hay_bloque, entrada_libre, enviar_datos, lectura_disponible;

    // La cabecera de entrada trae firma [7:0], ID [23:8], cantidad [30:24]
    // y sentido de la transferencia [31], donde 1 significa lectura.
    // Si Tcl repite el último ID porque no recibió confirmación a tiempo,
    // el bloque no se ejecuta otra vez y el cursor se queda donde estaba.
    wire [6:0] n = cabecera_in[30:24];
    wire id_nuevo = !hay_bloque || cabecera_in[23:8] == id + 16'd1;
    wire solicitud_valida = cabecera_in[7:0] == 8'ha5 &&
        cabecera_in[31] == leer && n != 0 && n <= 64 && id_nuevo;
    wire [6:0] grupos = leer ? 7'd1 : n + 7'd1;
    wire lectura_perdida = bloque_leer && !lectura_disponible;
    // Estados que consulta Tcl: libre (0), pendiente (1), listo (2), rechazo (3).
    wire [1:0] estado = !hay_bloque ? 2'd0 : pendiente ? 2'd1 :
        fallo || lectura_perdida ? 2'd3 : 2'd2;

    // Para pedir una lectura basta con la cabecera. Para escribir también
    // deben llegar todas las palabras indicadas. Update-DR comprueba la longitud.
    assign aceptar = habilitado && actualizar && entrada_libre &&
        solicitud_valida && grupo_in == grupos && bits_in[4:0] == 0;
    assign buffer_we = !reset && habilitado && !leer && desplazar && entrada_libre &&
        solicitud_valida && grupo_in != 0 && grupo_in < grupos && bits_in[4:0] == 31;
    assign buffer_re = !reset && habilitado && leer && desplazar && enviar_datos &&
        grupo_out < cantidad && bits_out[4:0] == 31;
    // Se pide la primera palabra al sacar el último bit de la cabecera.
    // Así la RAM tiene el dato a tiempo para el siguiente grupo de 32 bits.
    assign buffer_addr = buffer_we ? grupo_in[5:0] - 6'd1 : grupo_out[5:0];
    assign buffer_wdata = {tdi, palabra_in[31:1]};
    assign tdo = grupo_out == 0 ? cabecera_out[0] :
        enviar_datos && grupo_out <= cantidad ? buffer_rdata[bits_out[4:0]] : 1'b0;

    always_ff @(posedge tck or posedge reset) begin
        if (reset) begin
            bits_in <= 0;
            bits_out <= 0;
            cabecera_in <= 0;
            cabecera_out <= 0;
            palabra_in <= 0;
            id <= 0;
            cantidad <= 0;
            bloque_leer <= 0;
            hay_bloque <= 0;
            entrada_libre <= 0;
            enviar_datos <= 0;
            lectura_disponible <= 0;
        end else if (habilitado) begin
            if (capturar) begin
                bits_in <= 0;
                bits_out <= 0;
                cabecera_in <= 0;
                // Si el buzón estaba ocupado al capturar, este scan no puede
                // escribir en el buffer, aunque el núcleo termine a mitad del envío.
                entrada_libre <= libre;
                cabecera_out <= {bloque_leer, cantidad, id, estado, 6'h2b};
                enviar_datos <= leer && bloque_leer && estado == 2;
            end else if (desplazar) begin
                if (bits_out <= MAX_BITS) bits_out <= bits_out + 1'b1;
                cabecera_out <= {1'b0, cabecera_out[31:1]};
                // La cadena física puede anteponer ceros en TDI. La cabecera A5
                // empieza con un 1 en el orden en que llegan los bits.
                // En TDO, la respuesta ya está lista desde Capture-DR.
                if (bits_in != 0 || tdi) begin
                    if (bits_in <= MAX_BITS) bits_in <= bits_in + 1'b1;
                    if (grupo_in == 0) cabecera_in <= {tdi, cabecera_in[31:1]};
                    else palabra_in <= {tdi, palabra_in[31:1]};
                end
                // Al empezar a reutilizar la RAM, los datos de la lectura anterior
                // ya no se pueden devolver, aunque la escritura quede incompleta.
                if (buffer_we) lectura_disponible <= 0;
            end else if (actualizar) begin
                entrada_libre <= 0;
                if (aceptar) begin
                    id <= cabecera_in[23:8];
                    cantidad <= n;
                    bloque_leer <= leer;
                    hay_bloque <= 1;
                    lectura_disponible <= leer;
                end
            end
        end
    end
endmodule
