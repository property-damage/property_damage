# A refund of a payment that already had a refund is credited one unit short,
# so a refund split in two credits less than the same refund made once. The
# system seeds this bug as `:split_refund`. Only a model that runs a refund
# both whole and split, and compares the two, can see it.
#
# Skipped: the entry compared two command paths of one target, and the new
# engine no longer runs a second execution of a plan. The entry returns when
# the model states its alternatives another way.
%PropertyDamage.Corpus.Entry{
  name: "split_refund",
  skip:
    "it compared two command paths of one target, and the engine no longer runs a second execution of a plan; it returns when the model states its alternatives another way"
}
