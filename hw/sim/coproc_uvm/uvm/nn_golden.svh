// Description: The golden vectors of the RM (vectors_<rm>.txt in ../coproc_rm,
//              from sw/host/rm_q_hls.py or rm_f_finn.py): features ->
//              recon, score. Sequences draw inputs from it, and the scoreboard
//              looks the outputs of a run up by the features it was given.
//
//              File: "n n_lat", then per vector: kind (D or R), 21 features,
//              21 recon values, score, n_lat latent values.

class nn_golden extends uvm_object;
  `uvm_object_utils(nn_golden)

  typedef struct {
    string   kind;
    shortint feat [N_FEAT];
    shortint recon[N_FEAT];
    int      score;
  } vec_t;

  vec_t vecs[$];
  protected int by_key[string];

  function new(string name = "nn_golden");
    super.new(name);
  endfunction

  static function string key(shortint feat[N_FEAT]);
    string s = "";
    foreach (feat[i]) s = {s, $sformatf("%0d,", feat[i])};
    return s;
  endfunction

  function void load(string file);
    int fd, n, n_lat, code, x;
    vec_t v;
    fd = $fopen(file, "r");
    if (fd == 0) `uvm_fatal("GOLDEN", $sformatf("cannot open %s", file))
    code = $fscanf(fd, "%d %d\n", n, n_lat);
    for (int k = 0; k < n; k++) begin
      code = $fscanf(fd, "%s", v.kind);
      foreach (v.feat[i]) begin
        code = $fscanf(fd, "%d", x);
        v.feat[i] = shortint'(x);
      end
      foreach (v.recon[i]) begin
        code = $fscanf(fd, "%d", x);
        v.recon[i] = shortint'(x);
      end
      code = $fscanf(fd, "%d", v.score);
      for (int i = 0; i < n_lat; i++) code = $fscanf(fd, "%d", x);
      if (code != 1) `uvm_fatal("GOLDEN", $sformatf("%s: short read at vector %0d", file, k))
      by_key[key(v.feat)] = vecs.size();
      vecs.push_back(v);
    end
    $fclose(fd);
    `uvm_info("GOLDEN", $sformatf("%0d vectors from %s", vecs.size(), file), UVM_LOW)
  endfunction

  function bit lookup(shortint feat[N_FEAT], output vec_t v);
    string k = key(feat);
    if (!by_key.exists(k)) return 0;
    v = vecs[by_key[k]];
    return 1;
  endfunction

endclass
