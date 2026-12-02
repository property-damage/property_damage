# A first capture of an authorization is booked against the authorization
# minted just before it, and its `Captured` event names that one. The smallest
# failing plan makes two payments of 1, each run as an authorization followed
# by a capture. The model holds no check: the run compares the events the
# model predicts with the events the service answers.
%PropertyDamage.Corpus.Entry{
  name: "previous_authorization",
  engine: PropertyDamage.Corpus.Engine.Next,
  system: Corpus.Next.Card.Service,
  bug: :previous_authorization,
  model: Corpus.Next.Card.Model,
  adapter: Corpus.Next.Card.Adapter,
  minimum: [
    %{
      command: :pay,
      amount: 1,
      path: [
        %{command: :authorize, amount: 1},
        %{command: :capture, authorization: :id, amount: 1}
      ]
    },
    %{
      command: :pay,
      amount: 1,
      path: [
        %{command: :authorize, amount: 1},
        %{command: :capture, authorization: :id, amount: 1}
      ]
    }
  ],
  compare: :ignore_ids,
  max_commands: 12,
  run_opts: [compare_events: true]
}
