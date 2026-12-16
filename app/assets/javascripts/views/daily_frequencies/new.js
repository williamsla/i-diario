$(function () {
  window.classrooms = [];
  window.disciplines = [];
  window.avaliations = [];

  var $form = $('#daily-frequency-new-form'),
      apiPaths = {
        disciplinesForDate: $form.data('disciplinesForDateUrl'),
        scheduleForDate: $form.data('scheduleForDateUrl'),
        fetchFrequencyType: $form.data('fetchFrequencyTypeUrl'),
        classNumbersByDiscipline: $form.data('classNumbersByDisciplineUrl'),
        currentDisciplineId: $form.data('currentDisciplineId')
      },
      $disciplineField = $(".discipline_field"),
      $classNumbersField = $(".class_numbers_field"),
      $globalAbsence = $("#daily_frequency_global_absence"),
      $examRuleNotFoundAlert = $('#exam-rule-not-found-alert'),
      $disciplinesEmptyAlert = $('#disciplines-empty-alert'),
      $disciplinesEmptyMessage = $('#disciplines-empty-message'),
      $frequencyDateHint = $('#frequency-date-hint'),
      isByDisciplineFrequency = false;

  var fetchClassrooms = function (params, callback) {
    if (_.isEmpty(window.classrooms)) {
      $.getJSON(Routes.classrooms_pt_br_path(params)).always(function (data) {
        window.classrooms = data;
        callback(window.classrooms);
      });
    } else {
      callback(window.classrooms);
    }
  };

  var fetchAvaliations = function (params, callback) {
    if (_.isEmpty(window.avaliations)) {
      $.getJSON('/teacher_avaliations?' + $.param(params)).always(function (data) {
        window.avaliations = data;
        callback(window.avaliations);
      });
    } else {
      callback(window.avaliations);
    }
  };

  var fetchExamRule = function (params, callback) {
    $.getJSON('/exam_rules?' + $.param(params)).always(function (data) {
      callback(data);
    });
  };

  var fetchFrequencyType = function (params, callback) {
    $.getJSON(apiPaths.fetchFrequencyType, params).always(function (data) {
      callback(data);
    });
  };

  var $classroom  = $('#daily_frequency_classroom_id');
  var $discipline = $('#daily_frequency_discipline_id');
  var $avaliation = $('#daily_frequency_avaliation_id');
  var $classNumbers = $('#class_numbers');
  var $frequencyDate = $('#daily_frequency_frequency_date');
  var $turnoField = $('.turno_field');
  var $turno = $('#daily_frequency_turno');
  var autoFillTimeout = null;

  // Guarda as aulas (ordem) por turno quando a disciplina existe em mais de um turno no dia.
  window.classNumbersByPeriod = {};

  var periodParam = function () {
    var $period = $('#daily_frequency_period');
    return $period.length ? $period.val() : '';
  };

  // AMS / responders podem envolver a lista (ex.: { daily_frequencies: [...] }).
  var normalizeDisciplinesPayload = function (raw) {
    var data = raw && raw.responseJSON != null ? raw.responseJSON : raw;

    if (data && _.isArray(data.disciplines)) {
      return { disciplines: data.disciplines, message: data.message || null, makeup: data.makeup === true };
    }
    if (_.isArray(data)) {
      return { disciplines: data, message: null };
    }
    if (data && _.isArray(data.daily_frequencies)) {
      return { disciplines: data.daily_frequencies, message: null };
    }
    if (data && _.isArray(data.disciplines)) {
      return { disciplines: data.disciplines, message: null };
    }
    return { disciplines: [], message: null };
  };

  var getInputValue = function ($input) {
    if (!$input || !$input.length) {
      return '';
    }

    try {
      if ($input.data('select2')) {
        return $input.select2('val');
      }
    } catch (e) {}

    return $input.val();
  };

  var fetchDisciplines = function (params, callback) {
    var frequencyDate = getInputValue($frequencyDate);
    if (!_.isEmpty(params.classroom_id) && !_.isEmpty(frequencyDate)) {
      $.getJSON(apiPaths.disciplinesForDate, {
        classroom_id: params.classroom_id,
        frequency_date: frequencyDate,
        period: periodParam()
      }).done(function (raw) {
        callback(normalizeDisciplinesPayload(raw));
      }).fail(function () {
        callback({
          disciplines: [],
          message: 'Não foi possível carregar as disciplinas para a data selecionada. Tente novamente.'
        });
      });
      return;
    }

    if (_.isEmpty(window.disciplines)) {
      $.getJSON('/disciplinas?' + $.param(params)).always(function (raw) {
        var payload = normalizeDisciplinesPayload(raw);
        window.disciplines = payload.disciplines;
        callback(payload);
      });
    } else {
      callback({ disciplines: window.disciplines, message: null });
    }
  };

  var setClassNumbersOnField = function (classNumbers) {
    var normalizedNumbers = _.chain(classNumbers || [])
      .map(function (number) { return parseInt(number, 10); })
      .filter(function (number) { return !isNaN(number); })
      .uniq()
      .sortBy(function (number) { return number; })
      .value();

    var selectedElements = _.map(normalizedNumbers, function (number) {
      var numberAsString = number.toString();
      return { id: numberAsString, name: numberAsString, text: numberAsString };
    });
    var selectedIds = _.map(selectedElements, function (element) { return element.id; });

    // Select2 legado: popular opções selecionadas e valor atual explicitamente.
    $classNumbers.select2('data', selectedElements);
    $classNumbers.select2('val', selectedIds);
    $classNumbers.val(selectedIds.join(','));
    $classNumbers.trigger('change');
  };

  var extractClassNumbersFromResponse = function (response) {
    if (_.isArray(response)) {
      return response;
    }

    if (!response || !_.isObject(response)) {
      return [];
    }

    if (_.isArray(response.class_numbers)) {
      return response.class_numbers;
    }

    if (_.isArray(response.daily_frequencies)) {
      return response.daily_frequencies;
    }

    return [];
  };

  var applyPeriodFromScheduleResponse = function (data) {
    var $period = $('#daily_frequency_period');
    if (!$period.length || !data || _.isArray(data)) {
      return;
    }
    if (data.period === undefined || data.period === null || data.period === '') {
      return;
    }
    $period.val(String(data.period));
  };

  var normalizePeriodKey = function (period) {
    return (period === undefined || period === null) ? '' : String(period);
  };

  var destroyTurnoSelect2 = function () {
    if (!$turno.length) {
      return;
    }

    try {
      if ($turno.data('select2')) {
        $turno.select2('destroy');
      }
    } catch (e) {}

    // Remove containers órfãos (ex.: init global que quebrou o campo).
    $turno.closest('.control-group').find('.select2-container').remove();
    $turno.next('.select2-container').remove();
    $turno.removeData('select2');
    $turno.val('');
    $turno.off('change.turno');
  };

  var initFrequencyDatepicker = function () {
    if (!$frequencyDate.length) {
      return;
    }

    if ($frequencyDate.hasClass('hasDatepicker')) {
      $frequencyDate.datepicker('destroy');
    }

    $frequencyDate.datepicker();

    var $calendarIcon = $frequencyDate.closest('.icon-addon').find('label.fa-calendar');
    $calendarIcon.off('click.frequencyDate').on('click.frequencyDate', function (e) {
      e.preventDefault();
      $frequencyDate.datepicker('show');
    });

    $frequencyDate.off('focus.frequencyDate').on('focus.frequencyDate', function () {
      $frequencyDate.datepicker('show');
    });
  };

  var PERIOD_LABELS = {
    '1': 'Matutino',
    '2': 'Vespertino',
    '3': 'Noturno',
    '4': 'Integral',
    '5': 'Intermediário'
  };

  var periodLabel = function (period) {
    var key = normalizePeriodKey(period && period.id !== undefined ? period.id : period);
    var fromPayload = period && (period.name || period.text);
    if (fromPayload && String(fromPayload) !== key) {
      return fromPayload;
    }
    return PERIOD_LABELS[key] || fromPayload || key;
  };

  var showTurnoSelector = function (periods) {
    var elements = _.map(periods, function (period) {
      var label = periodLabel(period);
      return { id: normalizePeriodKey(period.id), name: label, text: label };
    });

    destroyTurnoSelect2();

    $turno.select2({
      data: elements,
      placeholder: $turno.data('placeholder') || 'Selecione o turno',
      allowClear: true,
      theme: 'classic',
      width: '100%',
      formatResult: function (el) {
        return "<div class='select2-user-result'>" + periodLabel(el) + "</div>";
      },
      formatSelection: function (el) {
        return "<div class='select2-user-result'>" + periodLabel(el) + "</div>";
      }
    });
    // Vazio por padrão: o professor precisa escolher o turno.
    $turno.select2('val', '');
    $turno.on('change.turno', function (e) {
      var selectedPeriod = normalizePeriodKey(e.val !== undefined ? e.val : $turno.select2('val'));
      $('#daily_frequency_period').val(selectedPeriod);

      var byPeriod = window.classNumbersByPeriod || {};
      var numbers = byPeriod[selectedPeriod] || byPeriod[String(parseInt(selectedPeriod, 10))] || [];
      setClassNumbersOnField(numbers);
      syncSubmitButtonState();
    });
    $turnoField.removeClass('hidden').show();

    // Até escolher o turno, período e aulas ficam em branco.
    $('#daily_frequency_period').val('');
    setClassNumbersOnField([]);
  };

  var hideTurnoSelector = function () {
    destroyTurnoSelect2();
    $turnoField.addClass('hidden').hide();
  };

  var handleClassNumbersResponse = function (data) {
    var requiresPeriodSelection = !!(data && data.requires_period_selection);
    var periods = (data && _.isArray(data.periods)) ? data.periods : [];
    window.classNumbersByPeriod = (data && _.isObject(data.class_numbers_by_period)) ?
      data.class_numbers_by_period : {};

    if (requiresPeriodSelection) {
      showTurnoSelector(periods);
      syncSubmitButtonState();
      return;
    }

    hideTurnoSelector();
    setClassNumbersOnField(extractClassNumbersFromResponse(data));
    applyPeriodFromScheduleResponse(data);
    syncSubmitButtonState();
  };

  var autoFillClassNumbersBySchedule = function () {
    var disciplineId = getInputValue($discipline);
    var classroomId = getInputValue($classroom);
    var frequencyDate = getInputValue($frequencyDate);

    if (_.isEmpty(disciplineId) || _.isEmpty(classroomId) || _.isEmpty(frequencyDate)) {
      hideTurnoSelector();
      setClassNumbersOnField([]);
      return;
    }

    $.getJSON(apiPaths.classNumbersByDiscipline, {
      classroom_id: classroomId,
      discipline_id: disciplineId,
      frequency_date: frequencyDate
    }).done(function (data) {
      handleClassNumbersResponse(data);
    }).fail(function () {
      hideTurnoSelector();
      setClassNumbersOnField([]);
    });
  };

  initFrequencyDatepicker();

  var scheduleAutoFillClassNumbers = function () {
    if (autoFillTimeout) {
      clearTimeout(autoFillTimeout);
    }

    autoFillTimeout = setTimeout(function () {
      autoFillClassNumbersBySchedule();
    }, 150);
  };

  var toggleFrequencyDateAlert = function (message) {
    if (message) {
      $disciplinesEmptyMessage.text(message);
      $disciplinesEmptyAlert.removeClass('hidden');
      $frequencyDateHint.text(message).removeClass('hidden');
      syncSubmitButtonState();
    } else {
      $disciplinesEmptyAlert.addClass('hidden');
      $disciplinesEmptyMessage.text('');
      $frequencyDateHint.text('').addClass('hidden');
      syncSubmitButtonState();
    }
  };

  var syncSubmitButtonState = function () {
    if (!$examRuleNotFoundAlert.hasClass('hidden') || !$disciplinesEmptyAlert.hasClass('hidden')) {
      $('form input[type=submit]').addClass('disabled');
      return;
    }

    if (!$turnoField.hasClass('hidden') && _.isEmpty(getInputValue($turno))) {
      $('form input[type=submit]').addClass('disabled');
      return;
    }

    $('form input[type=submit]').removeClass('disabled');
  };

  var applyDisciplinesToSelect = function (payload) {
    var disciplines = payload.disciplines || [];
    var selectedDisciplines = _.map(disciplines, function (discipline) {
      var label = discipline.description || discipline.name || discipline.text || '';
      return { id: discipline.id, text: label, name: label };
    });
    var previousDiscipline = getInputValue($discipline);
    $discipline.select2({ data: selectedDisciplines });
    if (selectedDisciplines.length === 1) {
      var onlyDisciplineId = selectedDisciplines[0].id;
      var alreadySelected = String(previousDiscipline) === String(onlyDisciplineId);
      // select2('val', id, true) dispara click() e abre a lista. O change nativo
      // atualiza aulas sem abrir o dropdown.
      $discipline.select2('val', onlyDisciplineId);
      if (!alreadySelected) {
        $discipline.trigger({ type: 'change', val: String(onlyDisciplineId) });
      }
    } else if (previousDiscipline && _.find(selectedDisciplines, function (d) { return String(d.id) === String(previousDiscipline); })) {
      $discipline.select2('val', previousDiscipline);
    } else {
      $discipline.val('').trigger('change');
    }
    toggleFrequencyDateAlert(payload.message);
    toggleOptionalHolidayMakeupBadge(payload.makeup);
  };

  var toggleOptionalHolidayMakeupBadge = function (isMakeup) {
    var $badge = $('#optional-holiday-makeup-badge');
    if (!$badge.length) {
      return;
    }

    if (isMakeup) {
      $badge.show();
    } else {
      $badge.hide();
    }
  };

  var reloadScheduleForSelectedDate = function () {
    var classroomId = getInputValue($classroom);
    var frequencyDate = getInputValue($frequencyDate);

    if (_.isEmpty(classroomId) || _.isEmpty(frequencyDate)) {
      toggleFrequencyDateAlert(null);
      toggleOptionalHolidayMakeupBadge(false);
      return;
    }

    $.getJSON(apiPaths.scheduleForDate, {
      classroom_id: classroomId,
      frequency_date: frequencyDate
    }).done(function (data) {
      toggleFrequencyDateAlert(data && data.available === false ? data.message : null);
    }).fail(function () {
      toggleFrequencyDateAlert('Não foi possível verificar o quadro de horários para a data selecionada. Tente novamente.');
    });
  };

  var reloadFrequencyDateAvailability = function () {
    if (isByDisciplineFrequency) {
      reloadDisciplinesForSelectedDate();
      return;
    }

    reloadScheduleForSelectedDate();
  };

  var reloadDisciplinesForSelectedDate = function () {
    if (!isByDisciplineFrequency) {
      reloadScheduleForSelectedDate();
      return;
    }

    var classroomId = getInputValue($classroom);
    var frequencyDate = getInputValue($frequencyDate);
    if (_.isEmpty(classroomId) || _.isEmpty(frequencyDate)) {
      scheduleAutoFillClassNumbers();
      return;
    }

    fetchDisciplines({ classroom_id: classroomId }, function (payload) {
      applyDisciplinesToSelect(payload);
      scheduleAutoFillClassNumbers();
    });
  };

  $('#daily_frequency_unity_id').on('change', function (e) {
    var params = {
      filter: {
        by_unity: e.val
      },
      find_by_current_teacher: true
    };

    window.classrooms = [];
    window.disciplines = [];
    window.avaliations = [];
    $classroom.val('').select2({ data: [] });
    $discipline.val('').select2({ data: [] });
    $avaliation.val('').select2({ data: [] });

    if (!_.isEmpty(e.val)) {
      fetchClassrooms(params, function (classrooms) {
        var selectedClassrooms = _.map(classrooms, function (classroom) {
          return { id:classroom['id'], text: classroom['description'] };
        });

        $classroom.select2({
          data: selectedClassrooms
        });
      });
    }
  });

  var examRuleParams = function(classroomId) {
    var params = { classroom_id: classroomId };
    var disciplineId = getInputValue($discipline) || apiPaths.currentDisciplineId;

    if (!_.isEmpty(disciplineId)) {
      params.discipline_id = disciplineId;
    }

    return params;
  };

  var checkExamRule = function(params){
    fetchExamRule(params, function(data){
      var examRule = data.exam_rule;
      if(!$.isEmptyObject(examRule)){
        $examRuleNotFoundAlert.addClass('hidden');

        if(examRule.frequency_type == 2 || examRule.allow_frequency_by_discipline){
          isByDisciplineFrequency = true;
          $globalAbsence.val(0);
          $disciplineField.show();
          reloadDisciplinesForSelectedDate();
        }else{
          isByDisciplineFrequency = false;
          $globalAbsence.val(1);
          $disciplineField.hide();
          $classNumbersField.hide();
          $discipline.val('').trigger('change');
          $classNumbers.val('').trigger('change');
          $discipline.select2({ data: [] });
          hideTurnoSelector();
          reloadScheduleForSelectedDate();
        }
      }else{
        $globalAbsence.val(0);
        $disciplineField.hide();
        $classNumbersField.hide();
        hideTurnoSelector();

        // Display alert
        $examRuleNotFoundAlert.removeClass('hidden');

        // Disable form submit
        $('form input[type=submit]').addClass('disabled');
      }
    });
  }

  var toggleClassNumbersByFrequencyType = function () {
    var classroomId = getInputValue($classroom);
    var disciplineId = getInputValue($discipline);

    if (_.isEmpty(classroomId) || _.isEmpty(disciplineId)) {
      $classNumbersField.hide();
      $classNumbers.val('').trigger('change');
      hideTurnoSelector();
      return;
    }

    fetchFrequencyType({
      classroom_id: classroomId,
      discipline_id: disciplineId
    }, function (frequencyType) {
      var normalizedFrequencyType = parseInt(frequencyType, 10);

      if (normalizedFrequencyType === 2) {
        $classNumbersField.show();
        scheduleAutoFillClassNumbers();
      } else {
        $classNumbersField.hide();
        $classNumbers.val('').trigger('change');
        hideTurnoSelector();
      }
    });
  };

  $classroom.on('change', function (e) {
    window.disciplines = [];
    window.avaliations = [];
    $discipline.val('').select2({ data: [] });
    $avaliation.val('').select2({ data: [] });
    toggleFrequencyDateAlert(null);

    if (!_.isEmpty(e.val)) {
      checkExamRule(examRuleParams(e.val));
    }

    toggleClassNumbersByFrequencyType();
  });

  $('#daily_frequency_discipline_id').on('change', function (e) {
    var params = {
      discipline_id: e.val,
      classroom_id: $classroom.val()
    };

    window.avaliations = [];
    $avaliation.val('').select2({ data: [] });

    if (!_.isEmpty(e.val)) {
      fetchAvaliations(params, function (avaliations) {
        var selectedAvaliations = _.map(avaliations, function (avaliation) {
          return { id: avaliation['id'], text: avaliation['description'] };
        });

        $avaliation.select2({
          data: selectedAvaliations
        });
      });
    }

    toggleClassNumbersByFrequencyType();
  });

  $frequencyDate.on('change changeDate valid-date', function () {
    reloadFrequencyDateAvailability();
  });

  $disciplineField.hide();
  $classNumbersField.hide();

  if($classroom.length && $classroom.val().length){
    checkExamRule(examRuleParams($classroom.val()));
  }

  if ($discipline.length && $discipline.val().length && $frequencyDate.length && $frequencyDate.val().length) {
    toggleClassNumbersByFrequencyType();
  }
});
