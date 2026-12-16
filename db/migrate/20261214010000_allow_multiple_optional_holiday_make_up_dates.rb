# frozen_string_literal: true

class AllowMultipleOptionalHolidayMakeUpDates < ActiveRecord::Migration[5.0]
  def change
    remove_index :optional_holiday_unity_makeups, name: 'idx_optional_holiday_unity_makeups_general'
    remove_index :optional_holiday_unity_makeups, name: 'idx_optional_holiday_unity_makeups_by_course'

    add_index :optional_holiday_unity_makeups,
              [:optional_holiday_id, :unity_id, :make_up_date],
              unique: true,
              where: 'course_id IS NULL',
              name: 'idx_optional_holiday_unity_makeups_general_date'

    add_index :optional_holiday_unity_makeups,
              [:optional_holiday_id, :unity_id, :course_id, :make_up_date],
              unique: true,
              where: 'course_id IS NOT NULL',
              name: 'idx_optional_holiday_unity_makeups_course_date'

    remove_index :optional_holiday_course_makeups, name: 'idx_optional_holiday_course_makeups_uniqueness'

    add_index :optional_holiday_course_makeups,
              [:optional_holiday_id, :course_id, :make_up_date],
              unique: true,
              name: 'idx_optional_holiday_course_makeups_date'

    create_table :optional_holiday_general_makeups do |t|
      t.references :optional_holiday, null: false, index: true, foreign_key: true
      t.references :user, index: true, foreign_key: true
      t.date :make_up_date, null: false
      t.string :equivalent_weekday

      t.timestamps
    end

    add_index :optional_holiday_general_makeups,
              [:optional_holiday_id, :make_up_date],
              unique: true,
              name: 'idx_optional_holiday_general_makeups_date'

    reversible do |dir|
      dir.up do
        execute <<-SQL.squish
          INSERT INTO optional_holiday_general_makeups (
            optional_holiday_id, user_id, make_up_date, equivalent_weekday, created_at, updated_at
          )
          SELECT id, user_id, make_up_date, equivalent_weekday, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
          FROM optional_holidays
          WHERE make_up_date IS NOT NULL
            AND makeup_scope = 'municipal'
        SQL
      end
    end
  end
end
