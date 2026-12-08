"""FEC behavioral testbench: GF(2^8) parity encode and single-symbol error correction."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
pb = int(k.get("parityBytes", 4))
dec = bool(k.get("decode", True))

(out / f"Fec{label}Tb.bsv").write_text(f'''package Fec{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Fec::*;

(* synthesize *)
module mkFec{label}Tb(Empty);
  FecIfc#(8, 32, {pb}) dut <- mkFec(FecCfg {{ decode: {str(dec).title()} }});
  Reg#(Bit#(8)) step <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);
  Reg#(Bool) irqObs <- mkConfigReg(False);

  rule obs_irq;
    irqObs <= dut.irq;
  endrule

  rule run;
    Bool failNow = False;
    case (step)
      0: noAction;
      1: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h3, wstrb: 4'hF }});
      end
      2: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'd2, wstrb: 4'hF }});
      end
      3: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h08, write: True, wdata: 32'h5A, wstrb: 4'hF }}); // msg[2]=0x5A
      end
      4: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h14, write: True, wdata: 32'h1, wstrb: 4'hF }}); // encode
      end
      7: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'd0, wstrb: 4'hF }});
      end
      8: begin
        let po <- dut.regs.access(RegReq {{ addr: 8'h18, write: False, wdata: 0, wstrb: 4'hF }});
        if (!irqObs || po.rdata != 32'h5A) begin $display("FAIL par=%02x irq=%b", po.rdata, irqObs); failNow = True; end
      end
      9: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h0C, write: True, wdata: 32'd2, wstrb: 4'hF }}); // err @ pos 2
      end
      10: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h10, write: True, wdata: 32'h33, wstrb: 4'hF }}); // err XOR 0x33
      end
      11: begin
        if ({str(dec).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 8'h14, write: True, wdata: 32'h2, wstrb: 4'hF }});
        end
      end
      14: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'd2, wstrb: 4'hF }});
      end
      15: begin
        if ({str(dec).title()}) begin
          let st <- dut.regs.access(RegReq {{ addr: 8'h20, write: False, wdata: 0, wstrb: 4'hF }});
          let dout <- dut.regs.access(RegReq {{ addr: 8'h1C, write: False, wdata: 0, wstrb: 4'hF }});
          if (st.rdata[2:0] != 3'b111 || dout.rdata != 32'h5A) begin
            $display("FAIL fec dec st=%08h d=%02x", st.rdata, dout.rdata);
            failNow = True;
          end
        end
      end
      default: if (step >= 17) begin
        if (bad || failNow) $finish(1);
        else begin $display("PASS FecTb"); $finish(0); end
      end
    endcase
    if (failNow) bad <= True;
    step <= step + 1;
  endrule
endmodule

endpackage
''', encoding="utf-8")
