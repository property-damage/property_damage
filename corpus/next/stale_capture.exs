# A first capture of an authorization other than the one minted last is
# refused. The smallest failing plan has two lanes. Each lane pays 1 as an
# authorization followed by a capture, so one lane's authorization is no
# longer the last by the time its capture runs.
%PropertyDamage.Corpus.Entry{
  name: "stale_capture",
  engine: PropertyDamage.Corpus.Engine.Next,
  system: Corpus.Next.Card.Service,
  bug: :stale_capture,
  model: Corpus.Next.Card.Model,
  adapter: Corpus.Next.Card.Adapter,
  minimum: [
    %{
      command: :pay,
      amount: 1,
      lane: 1,
      path: [
        %{command: :authorize, amount: 1},
        %{command: :capture, authorization: :id, amount: 1}
      ]
    },
    %{
      command: :pay,
      amount: 1,
      lane: 2,
      path: [
        %{command: :authorize, amount: 1},
        %{command: :capture, authorization: :id, amount: 1}
      ]
    }
  ],
  compare: :ignore_ids,
  max_commands: 4,
  run_opts: [lanes: 2, lane_steps: 3, yields: 1]
}
