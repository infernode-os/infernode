Stripe: module {
	PATH:	con "/dis/lib/stripe.dis";

	init:	fn(apikey: string): string;

	# Charge a customer's saved payment method: a PaymentIntent
	# created and confirmed, off_session.  amount in the smallest
	# currency unit (cents for USD).
	charge:	fn(amount: int, currency, description, customer, paymentmethod, idempotencykey: string): (string, string, string, int);
		# returns (payment_intent_id, status, error, uncertain):
		#   status "succeeded" is paid; "processing" accepted, not settled
		#   error, uncertain=0: Stripe's refusal (a decline); not paid
		#   error, uncertain=1: what Stripe did is not known; the same
		#     request with the same idempotency key is safe to resend

	# a charge's response, as charge reads it (exposed for tests)
	chargeresult:	fn(statuscode: int, body: string): (string, string, string, int);

	# Get account balance
	balance:	fn(): (string, string);
		# returns (formatted balance string, error)

	# List recent charges
	recent:		fn(count: int): (string, string);
		# returns (formatted list, error)
};
