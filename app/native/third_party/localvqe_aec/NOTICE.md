LocalVQE v1.4 adaptive echo-cancellation frontend.
Vendored from soniqo/speech-swift, commit a57702e6f523fa36ac5532d2bdc5f35f701a052c.
Sources/LocalVQEAECFrontend/LocalVQEAECFrontend.cpp and include/LocalVQEAECFrontend.h.
Derived upstream: localai-org/LocalVQE, Apache-2.0.
The controller, delay estimator and adaptive-filter implementation are unmodified.
HypnoPitch supplies its own Core ML adapter and matched spectral codec, based on
speech-swift's LocalVQEAECCodec.swift, at the same revision, under Apache-2.0.
