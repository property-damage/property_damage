# A second capture of one authorization captures again, answering as a first
# capture does, so the payment is booked twice. The smallest failing plan
# pays 1 as an authorization followed by a capture sent twice. The model
# holds no check: the run compares the events the model predicts with the
# events the service answers.
%PropertyDamage.Corpus.Entry{
  name: "repeated_capture",
  engine: PropertyDamage.Corpus.Engine.Next,
  system: Corpus.Next.Card.Service,
  bug: :repeated_capture,
  model: Corpus.Next.Card.Model,
  adapter: Corpus.Next.Card.Adapter,
  minimum: [
    %{
      command: :pay,
      amount: 1,
      path: [
        %{command: :authorize, amount: 1},
        %{command: :capture, authorization: :id, amount: 1},
        %{command: :capture, authorization: :id, amount: 1}
      ]
    }
  ],
  compare: :ignore_ids,
  max_commands: 12,
  run_opts: [compare_events: true]
}
