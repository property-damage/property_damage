# The third express refund of one payment is refused, where express is an
# assign of each entry of a split and the service reads it from the assigns of
# the leaf. A payment gets at most one refund step, so the third refund comes
# only from a refund that splits twice. The smallest failing plan pays 4, then
# refunds 3 as three express refunds of 1. The refund command has no express
# field, so the plan shows each leaf's express assign under path.
%PropertyDamage.Corpus.Entry{
  name: "third_express_refund_by_assign",
  engine: PropertyDamage.Corpus.Engine.Next,
  system: Corpus.Next.Express.Service,
  bug: :express_limit,
  model: Corpus.Next.Express.AssignModel,
  adapter: Corpus.Next.Express.AssignAdapter,
  minimum: [
    %{command: :pay, amount: 4},
    %{
      command: :refund,
      payment: :id,
      amount: 3,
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
