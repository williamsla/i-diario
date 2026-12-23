class CreateAverageFormulasAndAddFormulaFieldsToExamRules < ActiveRecord::Migration[5.0]
  def change
    create_table :average_formulas do |t|
      t.string :api_code, null: false
      t.string :name
      t.string :expression, null: false
      t.integer :formula_type
      t.boolean :replace_lowest_score, default: false, null: false

      t.timestamps
    end

    add_index :average_formulas, :api_code, unique: true

    add_column :exam_rules, :formula_media_api_code, :string
    add_column :exam_rules, :formula_recovery_api_code, :string
    add_column :exam_rules, :average_formula, :string
    add_column :exam_rules, :recovery_formula, :string
    add_column :exam_rules, :recovery_formula_replace_lowest, :boolean, default: false, null: false

    add_column :recovery_exam_rules, :replace_lowest_score, :boolean, default: false, null: false
  end
end
