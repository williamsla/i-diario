class AverageFormula < ApplicationRecord
  MEDIA_FINAL = 1
  MEDIA_RECUPERACAO = 2

  validates :api_code, :expression, presence: true
  validates :api_code, uniqueness: true

  def recovery?
    formula_type.to_i == MEDIA_RECUPERACAO
  end
end
