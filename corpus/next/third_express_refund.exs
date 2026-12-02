# The third express refund of one payment is refused. A payment gets at most
# one refund step, so the third refund comes only from a refund that splits
# twice. The smallest failing plan pays 4, then refunds 3 as three express
# refunds of 1.
%PropertyDamage.Corpus.Entry{
  name: "third_express_refund",
  engine: PropertyDamage.Corpus.Engine.Next,
  system: Corpus.Next.Express.Service,
  bug: :express_limit,
  model: Corpus.Next.Express.FieldModel,
  adapter: Corpus.Next.Express.Adapter,
  minimum: [
    %{command: :pay, amount: 4},
    %{
      command: :refund,
      payment: :id,
      amount: 3,
      express: false,
      path: [
        %{command: :refund, payment: :id, amount: 1, express: true},
        %{command: :refund, payment: :id, amount: 1, express: true},
        %{command: :refund, payment: :id, amount: 1, express: true}
      ]
    }
  ],
  compare: :ignore_ids,
  max_commands: 8
}
