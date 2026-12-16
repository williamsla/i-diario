# frozen_string_literal: true

FactoryGirl.define do
  factory :optional_holiday_general_makeup do
    optional_holiday
    user
    make_up_date { Date.current + 2.days }
  end
end
