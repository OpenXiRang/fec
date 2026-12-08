package Fec;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import FecRegs::*;

typedef struct {
  Bool decode;
} FecCfg;

interface FecIfc#(numeric type aw, numeric type dw, numeric type parityBytes);
  interface RegIf#(aw, dw) regs;
  (* always_ready *) method Bool irq;
endinterface

function Bit#(8) gfMul(Bit#(8) a, Bit#(8) b);
  Bit#(8) p = 0;
  Bit#(8) aa = a;
  Bit#(8) bb = b;
  for (Integer i = 0; i < 8; i = i + 1) begin
    if (bb[0] == 1'b1) p = p ^ aa;
    Bit#(1) hi = aa[7];
    aa = aa << 1;
    if (hi == 1'b1) aa = aa ^ 8'h1D; // poly 0x11D
    bb = bb >> 1;
  end
  return p;
endfunction

function Bit#(8) gfPowAlpha(Integer n);
  Bit#(8) res = 1;
  for (Integer i = 0; i < n; i = i + 1) res = gfMul(res, 8'h02);
  return res;
endfunction

module mkFec#(FecCfg cfg)(FecIfc#(aw, dw, parityBytes))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw), Add#(_w0, 32, dw));

  FecRegsIfc#(aw, dw) r <- mkFecRegs;

  Integer nPar = valueOf(parityBytes);
  Vector#(8, Reg#(Bit#(8))) msg <- replicateM(mkConfigReg(0));
  Vector#(parityBytes, Reg#(Bit#(8))) parMem <- replicateM(mkConfigReg(0));
  Reg#(Bit#(8)) s0R    <- mkConfigReg(0);
  Reg#(Bool)    doneR  <- mkConfigReg(False);
  Reg#(Bool)    errR   <- mkConfigReg(False);
  Reg#(Bool)    fixR   <- mkConfigReg(False);

  Reg#(Bool)    cmdP[2] <- mkCReg(2, False);
  Reg#(Bit#(8)) cmdV[2] <- mkCReg(2, 0);

  Bit#(8) pRd = 0;
  for (Integer i = 0; i < nPar; i = i + 1)
    if (r.sym_idx == fromInteger(i)) pRd = parMem[i];

  Bit#(8) dRd = 0;
  for (Integer i = 0; i < 8; i = i + 1)
    if (r.sym_idx == fromInteger(i)) dRd = msg[i];

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(16) np16 = fromInteger(nPar);
    r.arch_id_in(32'h0600_0073);
    r.cap_in({ 15'b0, pack(cfg.decode), np16 });
    r.version_in(32'h0001_0000);
    r.par_out_in(zeroExtend(pRd));
    r.data_out_in(zeroExtend(dRd));
    r.sts_in({ 16'b0, s0R, 5'b0, pack(fixR), pack(errR), pack(doneR) });
  endrule

  rule step_fec;
    if (cmdP[0]) begin
      cmdP[0] <= False;
      Bit#(8) c = cmdV[0];
      if (c == 8'h1) begin
        // Compute parity bytes S_k(msg) = sum_{i=0..7} msg[i] * alpha^(i*k) so decode sees zero syndromes when clean
        for (Integer k = 0; k < nPar; k = k + 1) begin
          Bit#(8) acc = 0;
          for (Integer i = 0; i < 8; i = i + 1)
            acc = acc ^ gfMul(msg[i], gfPowAlpha(i * k));
          parMem[k] <= acc;
        end
        s0R <= 0; errR <= False; fixR <= False; doneR <= True;
      end else if (c == 8'h2 && cfg.decode) begin
        Vector#(8, Bit#(8)) rx = readVReg(msg);
        for (Integer i = 0; i < 8; i = i + 1)
          if (r.err_pos == fromInteger(i)) rx[i] = rx[i] ^ r.err_val[7:0];
        Bit#(8) syn0 = 0;
        Bit#(8) syn1 = 0;
        for (Integer i = 0; i < 8; i = i + 1) begin
          syn0 = syn0 ^ rx[i];
          syn1 = syn1 ^ gfMul(rx[i], gfPowAlpha(i));
        end
        syn0 = syn0 ^ parMem[0];
        syn1 = syn1 ^ parMem[1];
        s0R <= syn0;
        if (syn0 != 0 || syn1 != 0) begin
          errR <= True;
          Bool found = False;
          for (Integer pos = 0; pos < 8; pos = pos + 1) begin
            if (gfMul(syn0, gfPowAlpha(pos)) == syn1 && !found) begin
              found = True;
              msg[pos] <= rx[pos] ^ syn0;
            end
          end
          fixR <= found;
        end else begin
          errR <= False; fixR <= False;
        end
        doneR <= True;
      end
    end
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(8) a = truncate(req.addr);
      if (req.write && r.ctrl[0] == 1'b1) begin
        Bit#(32) v = truncate(req.wdata);
        if (a == 8'h08) begin
          for (Integer i = 0; i < 8; i = i + 1)
            if (r.sym_idx == fromInteger(i)) msg[i] <= v[7:0];
        end else if (a == 8'h14 && v[7:0] != 0) begin
          cmdP[1] <= True;
          cmdV[1] <= v[7:0];
        end
      end
      let rsp <- r.regs.access(req);
      return rsp;
    endmethod
  endinterface

  method Bool irq = doneR && (r.ctrl[1] == 1'b1);
endmodule

endpackage
