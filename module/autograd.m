Autograd: module {
	PATH: con "/dis/ml/autograd.dis";

	OP_LEAF, OP_ADD, OP_SUB, OP_MUL, OP_MATMUL, OP_SCALE,
	OP_ADDBIAS, OP_TRANSPOSE, OP_RELU, OP_GELU, OP_TANH,
	OP_LAYERNORM, OP_SOFTMAX_CE, OP_MSE, OP_EMBED, OP_CAUSAL_ATTN: con iota;

	Tensor: adt {
		id:            int;
		data:          Ndarray->ndarray;
		grad:          Ndarray->ndarray;
		op:            int;
		parents:       list of ref Tensor;
		scalar:        real;
		indices:       array of int;
		cache1:        array of real;
		cache2:        array of real;
		requires_grad: int;
		visited:       int;

		backward:  fn(t: self ref Tensor);
		zero_grad: fn(t: self ref Tensor);
	};

	AdamW: adt {
		params: list of ref Tensor;
		m:      array of array of real;
		v:      array of array of real;
		t:      int;
		lr:     real;
		beta1:  real;
		beta2:  real;
		eps:    real;
		wd:     real;

		new:       fn(params: list of ref Tensor, lr, wd: real): ref AdamW;
		step:      fn(opt: self ref AdamW);
		zero_grad: fn(opt: self ref AdamW);
	};

	init:         fn();
	tensor:       fn(d: Ndarray->ndarray, req_grad: int): ref Tensor;
	param:        fn(m, n: int, std: real): ref Tensor;
	zeros_param:  fn(m, n: int): ref Tensor;
	ones_param:   fn(m, n: int): ref Tensor;

	add:          fn(a, b: ref Tensor): ref Tensor;
	sub:          fn(a, b: ref Tensor): ref Tensor;
	mul:          fn(a, b: ref Tensor): ref Tensor;
	matmul:       fn(a, b: ref Tensor): ref Tensor;
	scale:        fn(a: ref Tensor, s: real): ref Tensor;
	add_bias:     fn(x, b: ref Tensor): ref Tensor;
	transpose:    fn(a: ref Tensor): ref Tensor;
	relu:         fn(a: ref Tensor): ref Tensor;
	gelu:         fn(a: ref Tensor): ref Tensor;
	tanh_op:      fn(a: ref Tensor): ref Tensor;
	layernorm:    fn(x, gamma, beta: ref Tensor, eps: real): ref Tensor;
	softmax_ce:   fn(logits: ref Tensor, targets: array of int): ref Tensor;
	mse_loss:     fn(pred, target: ref Tensor): ref Tensor;
	embed:        fn(table: ref Tensor, indices: array of int): ref Tensor;
	causal_attn:  fn(q, k, v: ref Tensor): ref Tensor;

	gradcheck:    fn(): int;
};
